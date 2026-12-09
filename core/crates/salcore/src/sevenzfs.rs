// SPDX-FileCopyrightText: 2026 Open Samandarin Authors
// SPDX-License-Identifier: GPL-2.0-or-later

//! 7z archiv jako virtuální souborový systém (jen pro čtení).
//!
//! Hlavičky (seznam položek) se čtou jednou při otevření do indexu. Šifrování
//! AES-256 obsahu nevyžaduje heslo pro výpis – heslo je potřeba až při čtení
//! šifrované položky (bez něj `PasswordRequired`, chybné `InvalidPassword`).
//! Archiv se šifrovanými hlavičkami (7-Zip „Šifrovat jména souborů“) bez hesla
//! nejde ani vypsat: `open` pak vrací `PasswordRequired` a UI se zeptá dřív,
//! než do archivu vstoupí.
//!
//! Data jsou v blocích; solidní blok obsahuje víc souborů za sebou a položku
//! uprostřed nejde dekódovat bez všech předchozích. Knihovna navíc data jen
//! „podává“ (closure s `Read` pro každou položku bloku), proto dekódování
//! bloku běží ve vlákně (`pump::DecoderWorker`): to čeká na požadavky
//! a položky mezi nimi přeskakuje. Čte-li se víc souborů v pořadí archivu
//! (rozbalení, kopie – viz `read_order`), stačí na celý blok jeden průchod.

use std::collections::BTreeMap;
use std::fs::File;
use std::path::{Path, PathBuf};
use std::sync::mpsc::{Receiver, RecvTimeoutError, SyncSender};
use std::sync::{Arc, Mutex};

use sevenz_rust2::{Archive, BlockDecoder, Error as SevenZipError, Password};

use crate::archive::{self, canonical_entry_name, EncryptionProbe, PasswordSlot};
use crate::error::{SalError, SalResult};
use crate::pump::{self, ChannelReader, ChannelWriter, Chunk, DecoderWorker, WorkerContext, WORKER_IDLE_TIMEOUT};
use crate::vfs::{ItemEncryption, Vfs, VfsItem, VfsItemKind, VfsKind, VfsReadStream, VfsWriteStream};

/// Rozdíl počátků času Windows (1601-01-01) a Unixu v sekundách.
const NT_TO_UNIX_SECONDS: u64 = 11_644_473_600;
/// Počet jednotek času NTFS (100 ns) za sekundu.
const NT_TICKS_PER_SECOND: u64 = 10_000_000;

/// Převede čas NTFS (100 ns od 1601-01-01) na unixový čas v sekundách;
/// čas před rokem 1970 se ořízne na 0.
fn nt_time_to_unix(ticks: u64) -> i64 {
    (ticks / NT_TICKS_PER_SECOND).saturating_sub(NT_TO_UNIX_SECONDS) as i64
}

/// Převede unixový čas na čas NTFS (pro položky vytvářeného archivu).
pub(crate) fn unix_to_nt_time(unix: i64) -> u64 {
    (unix.max(0) as u64 + NT_TO_UNIX_SECONDS) * NT_TICKS_PER_SECOND
}

/// Chyba souboru z knihovny 7z (I/O, otevření) jako chyba jádra; jiná chyba = None.
pub(crate) fn file_error(error: SevenZipError) -> Option<SalError> {
    match error {
        SevenZipError::Io(io_error, _) | SevenZipError::FileOpen(io_error, _) => Some(SalError::from(io_error)),
        _ => None,
    }
}

/// Převede chybu knihovny 7z na chybu jádra.
///
/// Parametry:
/// - `error` – chyba z crate `sevenz_rust2`,
/// - `password_given` – čtení probíhalo se zadaným heslem; chyba dekódování
///   šifrovaných dat pak nejspíš znamená chybné heslo (7z heslo neověřuje,
///   špatné heslo se projeví až nesmyslnými daty nebo kontrolním součtem).
fn map_error(error: SevenZipError, password_given: bool) -> SalError {
    match error {
        SevenZipError::PasswordRequired => SalError::PasswordRequired,
        SevenZipError::MaybeBadPassword(_) => SalError::InvalidPassword,
        SevenZipError::ChecksumVerificationFailed if password_given => SalError::InvalidPassword,
        SevenZipError::FileNotFound => SalError::NotFound,
        other @ (SevenZipError::Io(..) | SevenZipError::FileOpen(..)) => file_error(other).unwrap_or(SalError::NotFound),
        other => SalError::Io(crate::i18n::trf("Archiv 7z nejde přečíst ({}).", &[&other])),
    }
}

/// Zjistí šifrování 7z archivu z hlaviček (pro odznak v panelu). Šifrované
/// hlavičky bez hesla nejdou přečíst – souhrn pak nese jen jejich metodu.
pub(crate) fn probe_encryption(archive_path: &Path) -> SalResult<EncryptionProbe> {
    let mut probe = EncryptionProbe::default();
    match Archive::open(archive_path) {
        Ok(archive) => {
            for (file_index, file) in archive.files.iter().enumerate() {
                if file.is_directory || file.is_anti_item {
                    continue;
                }
                probe.add(&file.name, file_encryption(&archive, file_index), file.size, is_symlink(file));
            }
        }
        Err(SevenZipError::PasswordRequired) => probe.summary.names_encryption = ItemEncryption::Aes256 as u32,
        Err(error) => return Err(map_error(error, false)),
    }
    Ok(probe)
}

/// Příznak 7-Zipu „horních 16 bitů atributů je unixový `st_mode`“.
const ATTRIBUTE_UNIX_EXTENSION: u32 = 0x8000;
/// Maska a hodnota typu „symbolický odkaz“ v unixovém módu.
const UNIX_TYPE_MASK: u32 = 0o170000;
const UNIX_TYPE_SYMLINK: u32 = 0o120000;
/// Nejdelší cíl symbolického odkazu uloženého v datech položky.
const MAX_LINK_TARGET: u64 = 4096;

/// Je položka symbolický odkaz (unixový typ v atributech, cíl v datech –
/// tak odkazy ukládá 7-Zip na Unixu i MicroCommander)?
fn is_symlink(file: &sevenz_rust2::ArchiveEntry) -> bool {
    file.has_windows_attributes
        && file.windows_attributes & ATTRIBUTE_UNIX_EXTENSION != 0
        && (file.windows_attributes >> 16) & UNIX_TYPE_MASK == UNIX_TYPE_SYMLINK
}

/// Šifrování souboru archivu: AES-256, pokud má data v šifrovaném bloku.
fn file_encryption(archive: &Archive, file_index: usize) -> ItemEncryption {
    let has_stream = archive.files.get(file_index).is_some_and(|file| file.has_stream);
    if has_stream && archive.is_file_encrypted(file_index) {
        ItemEncryption::Aes256
    } else {
        ItemEncryption::None
    }
}

/// Jedna položka indexu (metadata z hlaviček archivu).
struct SevenZipIndexEntry {
    /// Pořadové číslo položky v archivu (index do `Archive::files`).
    file_index: usize,
    /// Blok s daty položky; `None` = položka bez dat (adresář, prázdný soubor).
    block_index: Option<usize>,
    size: u64,
    mtime: i64,
    kind: VfsItemKind,
    encryption: ItemEncryption,
}

/// Požadavek na obsah jedné položky bloku (odpověď jde kanálem `tx`).
struct BlockRequest {
    file_index: usize,
    tx: SyncSender<Chunk>,
}

/// Klíč vlákna dekodéru: blok a heslo, se kterým se dekóduje.
type BlockKey = (usize, Option<String>);

/// Vlákno dekódující jeden blok (viz popis modulu).
type BlockWorker = DecoderWorker<BlockKey, BlockRequest>;

/// Data vlákna dekódujícího blok (vlastní je vlákno, ne VFS).
struct BlockDecoding {
    archive_path: PathBuf,
    archive: Arc<Archive>,
    /// Pořadová čísla položek s daty v bloku, v pořadí dat.
    stream_files: Arc<Vec<usize>>,
    block_index: usize,
    password: Option<String>,
}

impl BlockDecoding {
    /// Tělo vlákna: projde blok a vydá vyžádané položky; nevyřízenému
    /// požadavku nakonec pošle chybu.
    fn run(self, requests: Receiver<BlockRequest>, context: WorkerContext) {
        let mut pending: Option<BlockRequest> = None;
        let result = self.decode_block(&requests, &context, &mut pending);
        // Nevyřízený požadavek: chyba dekódování, nebo položka v bloku nebyla.
        if let Some(request) = pending {
            let error = match result {
                Err(error) => map_error(error, self.password.is_some()),
                Ok(()) => SalError::NotFound,
            };
            let _ = request.tx.send(Err(error));
        }
    }

    /// Dekóduje blok a vydává položky podle požadavků. Rozpracovaný požadavek
    /// zůstává v `pending`, aby mu volající mohl poslat chybu.
    fn decode_block(
        &self,
        requests: &Receiver<BlockRequest>,
        context: &WorkerContext,
        pending: &mut Option<BlockRequest>,
    ) -> Result<(), SevenZipError> {
        let mut file = File::open(&self.archive_path)?;
        let password = self.password.as_deref().map(Password::from).unwrap_or_else(Password::empty);
        // Closure dostává položky s daty v pořadí `stream_files` (číslo položky ne).
        let mut position = 0;
        let decoder = BlockDecoder::new(1, self.block_index, &self.archive, &password, &mut file);
        decoder.for_each_entries(&mut |_entry, reader| {
            let file_index = self.stream_files.get(position).copied().unwrap_or(usize::MAX);
            position += 1;
            // Bez čekajícího požadavku: počkat na další (nečinnost/zavřené VFS = konec).
            if pending.is_none() {
                match requests.recv_timeout(WORKER_IDLE_TIMEOUT) {
                    Ok(request) => *pending = Some(request),
                    Err(RecvTimeoutError::Timeout | RecvTimeoutError::Disconnected) => return Ok(false),
                }
            }
            let wanted = pending.as_ref().map_or(usize::MAX, |request| request.file_index);
            // Vyžádaná položka leží dál – tuto dekodér přečte a zahodí.
            if wanted > file_index {
                return Ok(true);
            }
            // Vyžádaná položka už je za dekodérem (nemá nastat, VFS to hlídá).
            if wanted < file_index {
                return Ok(false);
            }
            // Vyžádaná položka: data po blocích kanálem (odesílatel zůstává
            // i v `pending` kvůli hlášení chyby dekódování).
            let Some(tx) = pending.as_ref().map(|request| request.tx.clone()) else {
                return Ok(false);
            };
            let mut writer = ChannelWriter::new(tx);
            match std::io::copy(reader, &mut writer).and_then(|_| std::io::Write::flush(&mut writer)) {
                Ok(()) => {}
                // Čtenář stream zahodil – zbytek bloku už se nedekóduje (další
                // požadavek dostane nové vlákno).
                Err(error) if error.kind() == std::io::ErrorKind::BrokenPipe => {
                    *pending = None;
                    return Ok(false);
                }
                Err(error) => return Err(error.into()),
            }
            // Nejdřív uvolnit vlákno, pak zavřít kanál (= konec dat).
            context.set_idle();
            drop(writer);
            *pending = None;
            Ok(true)
        })?;
        Ok(())
    }
}

/// VFS nad 7z archivem na disku.
pub struct SevenZipFs {
    archive_path: PathBuf,
    /// Naparsované hlavičky (sdílené s vlákny dekodéru).
    archive: Arc<Archive>,
    /// Položky s daty každého bloku v pořadí dat (index = číslo bloku).
    block_files: Vec<Arc<Vec<usize>>>,
    index: BTreeMap<String, SevenZipIndexEntry>,
    /// Heslo pro šifrované položky (zadává UI, platí pro celý archiv).
    password: PasswordSlot,
    /// Archiv obsahuje šifrovaná data nebo šifrované hlavičky.
    any_encrypted: bool,
    /// Poslední vlákno dekódování bloku (pro čtení položek v pořadí archivu).
    worker: Mutex<Option<BlockWorker>>,
}

impl SevenZipFs {
    /// Otevře 7z archiv a sestaví index položek.
    ///
    /// Parametry:
    /// - `archive_path` – cesta k archivu na lokálním disku,
    /// - `password` – heslo (nutné jen u šifrovaných hlaviček; jinak se
    ///   uloží pro pozdější čtení šifrovaných položek).
    ///
    /// Šifrované hlavičky bez hesla vrací `PasswordRequired`, s chybným
    /// heslem `InvalidPassword`.
    pub fn open(archive_path: &Path, password: Option<&str>) -> SalResult<SevenZipFs> {
        let (archive, headers_encrypted) = match Archive::open(archive_path) {
            Ok(archive) => (archive, false),
            // Hlavičky jsou šifrované – bez hesla nejde ani výpis.
            Err(SevenZipError::PasswordRequired) => {
                let Some(password) = password.filter(|password| !password.is_empty()) else {
                    return Err(SalError::PasswordRequired);
                };
                // Chyba souboru zůstává; nesmyslné hlavičky = chybné heslo.
                let archive = Archive::open_with_password(archive_path, &Password::from(password))
                    .map_err(|error| file_error(error).unwrap_or(SalError::InvalidPassword))?;
                (archive, true)
            }
            Err(error) => return Err(map_error(error, false)),
        };

        let mut index = BTreeMap::new();
        let mut any_encrypted = headers_encrypted;
        for (file_index, file) in archive.files.iter().enumerate() {
            let name = canonical_entry_name(&file.name);
            // Kořen archivu a „anti“ položky (záznamy o smazání při aktualizaci) nejsou položky výpisu.
            if name.is_empty() || file.is_anti_item {
                continue;
            }
            let block_index = if file.has_stream { archive.stream_map.file_block_index.get(file_index).copied().flatten() } else { None };
            let encryption = file_encryption(&archive, file_index);
            any_encrypted |= encryption.is_encrypted();
            let entry = SevenZipIndexEntry {
                file_index,
                block_index,
                size: if file.is_directory { 0 } else { file.size },
                mtime: if file.has_last_modified_date { nt_time_to_unix(file.last_modified_date.into()) } else { 0 },
                kind: if file.is_directory {
                    VfsItemKind::Dir
                } else if is_symlink(file) && block_index.is_some() {
                    VfsItemKind::Link
                } else {
                    VfsItemKind::File
                },
                encryption,
            };
            // U duplicitních jmen platí poslední záznam (jako při rozbalování).
            index.insert(name, entry);
        }
        // Položky s daty podle bloků (vlákno dekodéru je potřebuje v pořadí dat).
        let mut block_files = vec![Vec::new(); archive.blocks.len()];
        for (file_index, file) in archive.files.iter().enumerate() {
            let block = archive.stream_map.file_block_index.get(file_index).copied().flatten();
            if let (true, Some(files)) = (file.has_stream, block.and_then(|block| block_files.get_mut(block))) {
                files.push(file_index);
            }
        }
        Ok(SevenZipFs {
            archive_path: archive_path.to_path_buf(),
            archive: Arc::new(archive),
            block_files: block_files.into_iter().map(Arc::new).collect(),
            index,
            password: PasswordSlot::new(password),
            any_encrypted,
            worker: Mutex::new(None),
        })
    }

    /// Pošle požadavek na položku vláknu, které ji umí vydat (stávajícímu,
    /// nebo novému pro její blok), a vrátí příjemce dat.
    fn request_entry(&self, entry: &SevenZipIndexEntry, block_index: usize) -> SalResult<Receiver<Chunk>> {
        let key: BlockKey = (block_index, self.password.get());
        let start = || {
            let decoding = BlockDecoding {
                archive_path: self.archive_path.clone(),
                archive: Arc::clone(&self.archive),
                stream_files: self.block_files.get(block_index).cloned().unwrap_or_default(),
                block_index,
                password: key.1.clone(),
            };
            DecoderWorker::spawn(key.clone(), true, move |requests, context| decoding.run(requests, context))
        };
        pump::request_entry(&self.worker, &key, entry.file_index, start, |tx| BlockRequest { file_index: entry.file_index, tx })
    }
}

impl Vfs for SevenZipFs {
    fn kind(&self) -> VfsKind {
        VfsKind::SevenZip
    }

    fn label(&self) -> String {
        archive::archive_label(&self.archive_path)
    }

    fn list(&self, path: &str) -> SalResult<Vec<VfsItem>> {
        Ok(archive::list_dir(&self.index, path, |name, entry| VfsItem {
            name: name.to_string(),
            size: entry.size,
            mtime: entry.mtime,
            kind: entry.kind,
            hidden: name.starts_with('.'),
            readonly: true,
            encryption: entry.encryption,
            link_to_dir: false,
        }))
    }

    fn open_read(&self, path: &str) -> SalResult<Box<dyn VfsReadStream>> {
        let entry = archive::find_entry(&self.index, path)
            .filter(|entry| entry.kind == VfsItemKind::File)
            .ok_or(SalError::NotFound)?;
        // Položka bez dat (prázdný soubor) se nedekóduje.
        let Some(block_index) = entry.block_index else {
            return Ok(Box::new(std::io::empty()));
        };
        // Šifrovaná položka bez hesla: chyba hned, bez spouštění dekodéru.
        if entry.encryption.is_encrypted() && self.password.get().is_none() {
            return Err(SalError::PasswordRequired);
        }
        let rx = self.request_entry(entry, block_index)?;
        Ok(Box::new(ChannelReader::open(rx, entry.size)?))
    }

    fn read_link(&self, path: &str) -> SalResult<Option<String>> {
        // Cíl odkazu je obsah jeho položky (rozumně krátký).
        let Some(entry) = archive::find_entry(&self.index, path).filter(|entry| entry.kind == VfsItemKind::Link) else {
            return Ok(None);
        };
        let Some(block_index) = entry.block_index else {
            return Ok(None);
        };
        if entry.encryption.is_encrypted() && self.password.get().is_none() {
            return Err(SalError::PasswordRequired);
        }
        let rx = self.request_entry(entry, block_index)?;
        let mut target = Vec::new();
        std::io::Read::read_to_end(&mut std::io::Read::take(ChannelReader::open(rx, entry.size)?, MAX_LINK_TARGET), &mut target)?;
        Ok(Some(String::from_utf8_lossy(&target).into_owned()))
    }

    fn read_order(&self, path: &str) -> Option<u64> {
        // Položky bloku jdou v archivu za sebou a bloky po sobě – pořadové
        // číslo položky s daty je tedy i pořadí dat.
        archive::read_order(
            &self.index,
            path,
            |entry| entry.block_index.map(|_| entry.file_index as u64),
            |entry| entry.kind == VfsItemKind::Dir,
        )
    }

    fn open_write(&self, _path: &str, _size_hint: Option<u64>) -> SalResult<Box<dyn VfsWriteStream>> {
        Err(archive::readonly_error())
    }

    fn mkdir(&self, _path: &str) -> SalResult<()> {
        Err(archive::readonly_error())
    }

    fn delete(&self, _path: &str, _recursive: bool) -> SalResult<()> {
        Err(archive::readonly_error())
    }

    fn rename(&self, _path: &str, _new_name: &str) -> SalResult<()> {
        Err(archive::readonly_error())
    }

    fn exists(&self, path: &str) -> SalResult<bool> {
        Ok(archive::exists(&self.index, path))
    }

    fn is_dir(&self, path: &str) -> SalResult<bool> {
        Ok(archive::is_dir(&self.index, path, |entry| entry.kind == VfsItemKind::Dir))
    }

    fn writable(&self) -> bool {
        false
    }

    fn set_password(&self, password: Option<&str>) -> bool {
        self.password.set(password);
        true
    }

    fn has_encrypted(&self) -> bool {
        self.any_encrypted
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::local::LocalFs;
    use crate::ops::NoProgress;
    use crate::pack::pack_7z;
    use std::fs;

    /// Připraví zdrojový strom (a.txt, prazdny.txt, pod/b.txt, pod/c.bin)
    /// a zabalí ho do 7z se zadaným heslem; vrací adresář testu a archiv.
    fn packed(tag: &str, password: Option<&str>, encrypt_names: bool) -> (PathBuf, PathBuf) {
        let base = std::env::temp_dir().join(format!("salcore-7z-{}-{}", tag, std::process::id()));
        let _ = fs::remove_dir_all(&base);
        fs::create_dir_all(base.join("src/pod")).unwrap();
        fs::write(base.join("src/a.txt"), b"obsah a").unwrap();
        fs::write(base.join("src/prazdny.txt"), b"").unwrap();
        fs::write(base.join("src/pod/b.txt"), b"tajny obsah b").unwrap();
        // Větší soubor přes víc bloků kanálu (ověří skládání dat po kouscích).
        let big: Vec<u8> = (0..700_000u32).map(|i| (i % 253) as u8).collect();
        fs::write(base.join("src/pod/c.bin"), &big).unwrap();
        let src = LocalFs::new(None).unwrap();
        let src_dir = base.join("src").to_string_lossy().to_string();
        let dest = base.join("out.7z");
        let stats = pack_7z(&src, &src_dir, &["a.txt", "prazdny.txt", "pod"], &dest, password, encrypt_names, &mut NoProgress).unwrap();
        assert_eq!((stats.files, stats.dirs), (4, 1));
        (base, dest)
    }

    /// Přečte celý soubor z VFS.
    fn read_all(vfs: &dyn Vfs, path: &str) -> SalResult<Vec<u8>> {
        let mut reader = vfs.open_read(path)?;
        let mut data = Vec::new();
        reader.read_to_end(&mut data).map_err(SalError::from)?;
        Ok(data)
    }

    #[test]
    fn test_plain_roundtrip_and_listing() {
        let (base, dest) = packed("plain", None, false);
        let vfs = SevenZipFs::open(&dest, None).unwrap();
        assert!(!vfs.has_encrypted());
        let root: Vec<String> = vfs.list("/").unwrap().into_iter().map(|item| item.name).collect();
        assert_eq!(root, vec!["a.txt", "pod", "prazdny.txt"]);
        assert!(vfs.is_dir("/pod").unwrap());
        assert_eq!(read_all(&vfs, "/pod/b.txt").unwrap(), b"tajny obsah b");
        assert_eq!(read_all(&vfs, "/prazdny.txt").unwrap(), b"");
        assert_eq!(read_all(&vfs, "/pod/c.bin").unwrap().len(), 700_000);
        // Čtení v pořadí archivu i zpět (nové sezení od začátku bloku).
        assert_eq!(read_all(&vfs, "/a.txt").unwrap(), b"obsah a");
        assert_eq!(read_all(&vfs, "/pod/b.txt").unwrap(), b"tajny obsah b");
        assert_eq!(read_all(&vfs, "/neni.txt").unwrap_err(), SalError::NotFound);
        fs::remove_dir_all(&base).unwrap();
    }

    #[test]
    fn test_concurrent_streams_from_one_block() {
        let (base, dest) = packed("concurrent", None, false);
        let vfs = SevenZipFs::open(&dest, None).unwrap();
        // Dva otevřené streamy téhož bloku najednou (např. porovnání souborů)
        // nesmí čekat jeden na druhý.
        let mut first = vfs.open_read("/a.txt").unwrap();
        let mut second = vfs.open_read("/pod/b.txt").unwrap();
        let mut text = String::new();
        second.read_to_string(&mut text).unwrap();
        assert_eq!(text, "tajny obsah b");
        text.clear();
        first.read_to_string(&mut text).unwrap();
        assert_eq!(text, "obsah a");
        fs::remove_dir_all(&base).unwrap();
    }

    #[test]
    fn test_encrypted_content() {
        let (base, dest) = packed("aes", Some("heslo123"), false);
        // Výpis bez hesla funguje, obsah ne.
        let vfs = SevenZipFs::open(&dest, None).unwrap();
        assert!(vfs.has_encrypted());
        let items = vfs.list("/pod").unwrap();
        assert_eq!(items[0].name, "b.txt");
        assert_eq!(items[0].encryption, ItemEncryption::Aes256);
        assert_eq!(read_all(&vfs, "/pod/b.txt").unwrap_err(), SalError::PasswordRequired);
        vfs.set_password(Some("spatne"));
        assert_eq!(read_all(&vfs, "/pod/c.bin").unwrap_err(), SalError::InvalidPassword);
        vfs.set_password(Some("heslo123"));
        assert_eq!(read_all(&vfs, "/pod/b.txt").unwrap(), b"tajny obsah b");
        assert_eq!(read_all(&vfs, "/pod/c.bin").unwrap().len(), 700_000);
        fs::remove_dir_all(&base).unwrap();
    }

    #[test]
    fn test_encrypted_headers() {
        let (base, dest) = packed("hdr", Some("heslo123"), true);
        // Šifrované hlavičky: bez hesla ani výpis, chybné heslo se pozná.
        assert_eq!(SevenZipFs::open(&dest, None).err(), Some(SalError::PasswordRequired));
        assert_eq!(SevenZipFs::open(&dest, Some("spatne")).err(), Some(SalError::InvalidPassword));
        // Jména souborů nejsou v archivu čitelná.
        let raw = fs::read(&dest).unwrap();
        assert!(!raw.windows(5).any(|window| window == b"b.txt"));
        let vfs = SevenZipFs::open(&dest, Some("heslo123")).unwrap();
        assert!(vfs.has_encrypted());
        assert_eq!(read_all(&vfs, "/pod/b.txt").unwrap(), b"tajny obsah b");
        fs::remove_dir_all(&base).unwrap();
    }

    #[test]
    fn test_probe_encryption() {
        // Bez hesla: nešifrované neprázdné soubory a druh archivu.
        let (base, dest) = packed("probe-plain", None, false);
        let probe = archive::probe_encryption(&dest).1.unwrap();
        assert_eq!((probe.summary.plain, probe.summary.aes256, probe.summary.kind), (3, 0, VfsKind::SevenZip.as_i32() as u32));
        fs::remove_dir_all(&base).unwrap();
        // AES obsahu: soubory s daty šifrované (prázdný soubor se nepočítá).
        let (base, dest) = packed("probe-aes", Some("heslo"), false);
        let probe = archive::probe_encryption(&dest).1.unwrap();
        assert_eq!((probe.summary.plain, probe.summary.aes256, probe.summary.names_encryption), (0, 3, 0));
        fs::remove_dir_all(&base).unwrap();
        // Šifrovaná jména: jen metoda hlaviček.
        let (base, dest) = packed("probe-hdr", Some("heslo"), true);
        let probe = archive::probe_encryption(&dest).1.unwrap();
        assert_eq!(probe.summary.names_encryption, ItemEncryption::Aes256 as u32);
        fs::remove_dir_all(&base).unwrap();
    }

    #[test]
    fn test_probe_and_open_archive() {
        let (base, dest) = packed("probe", None, false);
        assert_eq!(archive::probe_archive(&dest), Some(VfsKind::SevenZip));
        let vfs = archive::open_archive(&dest).unwrap().unwrap();
        assert_eq!(vfs.kind(), VfsKind::SevenZip);
        assert_eq!(vfs.label(), "out.7z");
        fs::remove_dir_all(&base).unwrap();
    }
}
