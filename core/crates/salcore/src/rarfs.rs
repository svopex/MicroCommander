// SPDX-FileCopyrightText: 2026 Open Samandarin Authors
// SPDX-License-Identifier: GPL-2.0-or-later

//! RAR archiv jako virtuální souborový systém (jen pro čtení).
//!
//! Podporuje RAR 1.3–4.x i RAR5/RAR7 (crate `rar-rs`, čistý Rust), solidní
//! archivy a šifrování: AES-256 (RAR5), AES-128 (RAR 3.x/4.x) i starší
//! šifry RAR 1.5/2.0. Šifrovaný obsah heslo pro výpis nepotřebuje, šifrované
//! hlavičky (WinRAR „Šifrovat jména souborů“, `-hp`) ano – `open` pak bez
//! hesla vrací `PasswordRequired` a UI se zeptá před vstupem do archivu.
//!
//! Knihovna obsah položky zapisuje do `Write` a její čtečku archivu nejde
//! předávat mezi vlákny. Čtečku proto vlastní vlákno dekodéru (`pump::DecoderWorker`),
//! které vyřizuje požadavky na položky a data posílá kanálem (viz `pump`).
//! Čtečka si u solidního archivu pamatuje, kam až dekódovala, takže čtení
//! dalších položek v pořadí archivu (rozbalení, kopie – viz `read_order`)
//! pokračuje místo dekódování od začátku.

use std::collections::BTreeMap;
use std::path::{Path, PathBuf};
use std::sync::mpsc::{Receiver, RecvTimeoutError, SyncSender};
use std::sync::Mutex;

use rar_rs::{ArchiveReader, EntryId, ExtractOptions, OpenOptions, RarError};

use crate::archive::{self, canonical_entry_name, EncryptionProbe, PasswordSlot};
use crate::error::{SalError, SalResult};
use crate::pump::{self, ChannelReader, ChannelWriter, Chunk, DecoderWorker, WorkerContext, WORKER_IDLE_TIMEOUT};
use crate::vfs::{ItemEncryption, Vfs, VfsItem, VfsItemKind, VfsKind, VfsReadStream, VfsWriteStream};

/// Převede chybu knihovny RAR na chybu jádra.
///
/// Parametry:
/// - `error` – chyba z crate `rar_rs`,
/// - `encrypted_with_password` – četla se šifrovaná data se zadaným heslem;
///   RAR 3/4 heslo neověřuje, chybné heslo se projeví až chybou dekódování
///   nebo kontrolního součtu.
fn map_error(error: RarError, encrypted_with_password: bool) -> SalError {
    match error {
        RarError::Encrypted(_) => SalError::PasswordRequired,
        RarError::WrongPassword => SalError::InvalidPassword,
        RarError::Io(io_error) => SalError::from(io_error),
        _ if encrypted_with_password => SalError::InvalidPassword,
        other => SalError::Io(crate::i18n::trf("Archiv RAR nejde přečíst ({}).", &[&other])),
    }
}

/// Otevře čtečku archivu, volitelně s heslem.
fn open_reader(archive_path: &Path, password: Option<&str>) -> Result<ArchiveReader, RarError> {
    let options = match password {
        Some(password) => OpenOptions::new().password(password),
        None => OpenOptions::new(),
    };
    ArchiveReader::open_with(archive_path, options)
}

/// Volby čtení položky: bez limitů velikosti (výchozí limity knihovny chrání
/// rozbalování neznámých archivů na disk, tady se čte jen to, oč si uživatel řekl).
fn read_options() -> ExtractOptions {
    ExtractOptions { max_unpacked_bytes: None, max_total_unpacked_bytes: None, ..Default::default() }
}

/// Požadavek na obsah jedné položky (odpověď jde kanálem `tx`).
struct ReadRequest {
    /// Pořadí položky v archivu.
    order: usize,
    /// Položka je šifrovaná a čte se se zadaným heslem (pro výklad chyb).
    encrypted_with_password: bool,
    tx: SyncSender<Chunk>,
}

/// Vlákno se čtečkou archivu; klíčem je heslo, se kterým archiv čte.
type ReaderWorker = DecoderWorker<Option<String>, ReadRequest>;

/// Tělo pracovního vlákna: otevře archiv a vyřizuje požadavky, dokud VFS
/// žije a vlákno není déle nečinné. Po chybě skončí (stav dekodéru solidního
/// archivu by nemusel odpovídat).
///
/// Parametry:
/// - `archive_path` – cesta k archivu,
/// - `password` – heslo pro čtení (None = bez hesla),
/// - `requests` – příchozí požadavky,
/// - `context` – stav sdílený s VFS.
fn run_worker(archive_path: &Path, password: Option<String>, requests: &Receiver<ReadRequest>, context: &WorkerContext) {
    let opened = open_reader(archive_path, password.as_deref());
    let mut reader = match opened {
        Ok(reader) => reader,
        Err(error) => {
            context.set_dead();
            // Chybu dostane první požadavek (další už jdou na nové vlákno).
            if let Ok(request) = requests.recv_timeout(WORKER_IDLE_TIMEOUT) {
                let _ = request.tx.send(Err(map_error(error, request.encrypted_with_password)));
            }
            return;
        }
    };
    // Identifikátory položek podle pořadí v archivu (patří k této čtečce).
    let ids: Vec<EntryId> = reader.entries().map(|entry| entry.id()).collect();
    loop {
        let request = match requests.recv_timeout(WORKER_IDLE_TIMEOUT) {
            Ok(request) => request,
            Err(RecvTimeoutError::Timeout | RecvTimeoutError::Disconnected) => break,
        };
        let Some(&id) = ids.get(request.order) else {
            let _ = request.tx.send(Err(SalError::NotFound));
            break;
        };
        let mut writer = ChannelWriter::new(request.tx);
        let result = reader.copy_entry_to_with_options(id, &mut writer, read_options());
        match result.map(|_| std::io::Write::flush(&mut writer)) {
            // Úspěch: nejdřív uvolnit vlákno, pak zavřít kanál (= konec dat),
            // aby čtenář, který hned otevře další položku, vlákno zastihl volné.
            Ok(Ok(())) => {
                context.set_idle();
                drop(writer);
            }
            // Zavřený kanál = čtenář stream zahodil; chybu už nikdo nečte.
            Ok(Err(_)) => break,
            Err(RarError::Io(io_error)) if io_error.kind() == std::io::ErrorKind::BrokenPipe => break,
            Err(error) => {
                writer.send_error(map_error(error, request.encrypted_with_password));
                break;
            }
        }
    }
}

/// Jedna položka indexu (metadata z hlaviček archivu).
struct RarIndexEntry {
    /// Pořadí položky s daty v archivu (podle něj pracovní vlákno najde
    /// položku); u pevného odkazu a kopie souboru pořadí cíle.
    order: usize,
    size: u64,
    mtime: i64,
    kind: VfsItemKind,
    encryption: ItemEncryption,
    /// Cíl symbolického odkazu (jen u `kind == Link`).
    link_target: Option<String>,
    /// Symbolický odkaz RAR 1.5–4.x z Unixu: cíl je v datech položky
    /// (přečte se až při `read_link`).
    link_in_data: bool,
}

/// Typy přesměrování položky RAR5 (záznam `EXTRA_FILE_REDIRECT`).
const REDIRECT_UNIX_SYMLINK: u64 = 1;
const REDIRECT_WINDOWS_SYMLINK: u64 = 2;
const REDIRECT_JUNCTION: u64 = 3;
const REDIRECT_HARDLINK: u64 = 4;
const REDIRECT_FILE_COPY: u64 = 5;

/// Kód hostitele Unix v hlavičce RAR 1.5–4.x.
const RAR4_HOST_UNIX: u64 = 3;
/// Maska typu souboru v unixovém módu (`st_mode`) a typy adresář a odkaz.
const UNIX_TYPE_MASK: u64 = 0o170000;
const UNIX_TYPE_DIR: u64 = 0o040000;
const UNIX_TYPE_SYMLINK: u64 = 0o120000;
/// Nejdelší cíl symbolického odkazu uloženého v datech položky (RAR 1.5–4.x).
const MAX_LINK_TARGET: u64 = 4096;

/// Unixový typ položky RAR 1.5–4.x vytvořené na Unixu (`st_mode` v atributech);
/// None u archivu z jiného systému nebo RAR5.
fn rar4_unix_type(family: rar_rs::detect::ArchiveFamily, entry: &rar_rs::ArchiveEntry) -> Option<u64> {
    (family == rar_rs::detect::ArchiveFamily::Rar15To40 && entry.host_os_raw() == RAR4_HOST_UNIX)
        .then(|| entry.attributes() & UNIX_TYPE_MASK)
}

/// Je položka adresář? U RAR 1.5–4.x z Unixu rozhoduje typ v `st_mode` –
/// knihovna tam testuje bit adresáře DOS (0x10), který je v unixovém módu
/// součástí práv, a běžné soubory by vypadaly jako adresáře.
fn entry_is_dir(family: rar_rs::detect::ArchiveFamily, entry: &rar_rs::ArchiveEntry) -> bool {
    match rar4_unix_type(family, entry) {
        Some(unix_type) => unix_type == UNIX_TYPE_DIR,
        None => entry.is_dir(),
    }
}

/// Je soubor RAR5 (ne RAR 1.5–4.x)? Rozhoduje podpis na začátku souboru.
fn is_rar5(archive_path: &Path) -> bool {
    use std::io::Read;
    let mut head = Vec::with_capacity(8);
    let _ = std::fs::File::open(archive_path).and_then(|file| file.take(8).read_to_end(&mut head));
    head.starts_with(rar_rs::detect::RAR5_SIGNATURE)
}

/// Je položka symbolický odkaz (přesměrování RAR5, nebo typ v `st_mode`
/// u RAR 1.5–4.x z Unixu)?
fn entry_is_symlink(family: rar_rs::detect::ArchiveFamily, entry: &rar_rs::ArchiveEntry) -> bool {
    matches!(entry.redirect(), Some((REDIRECT_UNIX_SYMLINK | REDIRECT_WINDOWS_SYMLINK | REDIRECT_JUNCTION, _)))
        || rar4_unix_type(family, entry) == Some(UNIX_TYPE_SYMLINK)
}

/// Šifrování dat položky (adresář šifrovaný není).
fn data_encryption(family: rar_rs::detect::ArchiveFamily, entry: &rar_rs::ArchiveEntry, is_dir: bool) -> ItemEncryption {
    if !is_dir && entry.is_encrypted() {
        entry_encryption(family, entry.version())
    } else {
        ItemEncryption::None
    }
}

/// Zjistí šifrování RAR archivu z hlaviček (pro odznak v panelu). Šifrované
/// hlavičky bez hesla nejdou přečíst – souhrn pak nese jen jejich metodu
/// (RAR5 AES-256, RAR 3/4 AES-128).
pub(crate) fn probe_encryption(archive_path: &Path) -> SalResult<EncryptionProbe> {
    let mut probe = EncryptionProbe::default();
    let reader = match open_reader(archive_path, None) {
        Ok(reader) => reader,
        Err(RarError::Encrypted(_)) => {
            let method = if is_rar5(archive_path) { ItemEncryption::Aes256 } else { ItemEncryption::Aes128 };
            probe.summary.names_encryption = method as u32;
            return Ok(probe);
        }
        Err(error) => return Err(map_error(error, false)),
    };
    let family = reader.family();
    for entry in reader.entries() {
        let entry = entry.metadata();
        if entry_is_dir(family, entry) {
            continue;
        }
        probe.add(entry.name(), data_encryption(family, entry, false), entry.size(), entry_is_symlink(family, entry));
    }
    Ok(probe)
}

/// VFS nad RAR archivem na disku.
pub struct RarFs {
    archive_path: PathBuf,
    index: BTreeMap<String, RarIndexEntry>,
    /// Heslo pro šifrované položky (zadává UI, platí pro celý archiv).
    password: PasswordSlot,
    /// Poslední vlákno se čtečkou archivu.
    worker: Mutex<Option<ReaderWorker>>,
    /// Archiv obsahuje šifrovaná data nebo šifrované hlavičky.
    any_encrypted: bool,
}

impl RarFs {
    /// Otevře RAR archiv a sestaví index položek.
    ///
    /// Parametry:
    /// - `archive_path` – cesta k archivu na lokálním disku,
    /// - `password` – heslo (nutné jen u šifrovaných hlaviček; jinak se
    ///   uloží pro pozdější čtení šifrovaných položek).
    pub fn open(archive_path: &Path, password: Option<&str>) -> SalResult<RarFs> {
        let password = password.filter(|password| !password.is_empty()).map(str::to_string);
        let reader = open_reader(archive_path, password.as_deref()).map_err(|error| match error {
            // Šifrované hlavičky: bez hesla „chybí heslo“, se zadaným heslem chybné heslo.
            RarError::Encrypted(_) if password.is_some() => SalError::InvalidPassword,
            other => map_error(other, false),
        })?;
        let family = reader.family();
        let mut index = BTreeMap::new();
        let mut any_encrypted = reader.has_encrypted_headers();
        for (order, entry) in reader.entries().enumerate() {
            let entry = entry.metadata();
            let name = canonical_entry_name(entry.name());
            if name.is_empty() {
                continue;
            }
            let is_dir = entry_is_dir(family, entry);
            let encryption = data_encryption(family, entry, is_dir);
            any_encrypted |= encryption.is_encrypted();
            let mut index_entry = RarIndexEntry {
                order,
                size: if is_dir { 0 } else { entry.size() },
                // RAR5 nese unixový čas, RAR 1.5–4.x místní čas DOS uložený jako
                // „UTC“ – stejně jako u ZIPu se bere beze změny. Bez času (odkazy) 0.
                mtime: if entry.has_mtime() { i64::from(entry.mtime()) } else { 0 },
                kind: if is_dir { VfsItemKind::Dir } else { VfsItemKind::File },
                encryption,
                link_target: None,
                link_in_data: false,
            };
            // Symbolický odkaz RAR 1.5–4.x z Unixu: cíl leží v datech položky.
            if rar4_unix_type(family, entry) == Some(UNIX_TYPE_SYMLINK) {
                index_entry.kind = VfsItemKind::Link;
                index_entry.link_in_data = true;
            }
            // Přesměrování RAR5: symbolický odkaz nese jen cíl, pevný odkaz
            // a kopie souboru čtou data dříve uložené položky cíle.
            match entry.redirect() {
                Some((REDIRECT_UNIX_SYMLINK | REDIRECT_WINDOWS_SYMLINK | REDIRECT_JUNCTION, target)) => {
                    index_entry.kind = VfsItemKind::Link;
                    index_entry.size = 0;
                    index_entry.link_target = Some(target);
                }
                Some((REDIRECT_HARDLINK | REDIRECT_FILE_COPY, target)) => {
                    let target_entry = index.get(&canonical_entry_name(&target)).filter(|target: &&RarIndexEntry| target.kind == VfsItemKind::File);
                    if let Some(target_entry) = target_entry {
                        index_entry.order = target_entry.order;
                        index_entry.size = target_entry.size;
                        index_entry.encryption = target_entry.encryption;
                    }
                }
                _ => {}
            }
            // U duplicitních jmen platí poslední záznam (jako při rozbalování).
            index.insert(name, index_entry);
        }
        Ok(RarFs {
            archive_path: archive_path.to_path_buf(),
            index,
            password: PasswordSlot::new(password.as_deref()),
            worker: Mutex::new(None),
            any_encrypted,
        })
    }

    /// Otevře čtení položky s daty: šifrovaná bez hesla hned chybou, jinak
    /// požadavek vláknu, které ji umí vydat (stávajícímu, nebo novému).
    fn open_entry(&self, entry: &RarIndexEntry) -> SalResult<ChannelReader> {
        let password = self.password.get();
        let encrypted = entry.encryption.is_encrypted();
        if encrypted && password.is_none() {
            return Err(SalError::PasswordRequired);
        }
        let start = || {
            let path = self.archive_path.clone();
            let thread_password = password.clone();
            DecoderWorker::spawn(password.clone(), false, move |requests, context| {
                run_worker(&path, thread_password, &requests, &context)
            })
        };
        // Šifrovaná položka se tu čte vždy se zadaným heslem (bez hesla skončila výše).
        let make_request = |tx| ReadRequest { order: entry.order, encrypted_with_password: encrypted, tx };
        let rx = pump::request_entry(&self.worker, &password, entry.order, start, make_request)?;
        ChannelReader::open(rx, entry.size)
    }
}

/// Metoda šifrování položky podle formátu archivu: RAR5 = AES-256, RAR 3.x/4.x
/// (kodek 2.9 a novější) = AES-128, starší RAR 1.5/2.0 mají vlastní slabé šifry
/// (vedené jako slabé šifrování, stejně jako ZipCrypto).
fn entry_encryption(family: rar_rs::detect::ArchiveFamily, version: rar_rs::ArchiveVersion) -> ItemEncryption {
    use rar_rs::detect::ArchiveFamily;
    use rar_rs::ArchiveVersion;
    match family {
        ArchiveFamily::Rar50Plus => ItemEncryption::Aes256,
        ArchiveFamily::Rar15To40 if matches!(version, ArchiveVersion::V29 | ArchiveVersion::V36) => ItemEncryption::Aes128,
        _ => ItemEncryption::ZipCrypto,
    }
}

impl Vfs for RarFs {
    fn kind(&self) -> VfsKind {
        VfsKind::Rar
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
        Ok(Box::new(self.open_entry(entry)?))
    }

    fn read_order(&self, path: &str) -> Option<u64> {
        archive::read_order(&self.index, path, |entry| Some(entry.order as u64), |entry| entry.kind == VfsItemKind::Dir)
    }

    fn read_link(&self, path: &str) -> SalResult<Option<String>> {
        let Some(entry) = archive::find_entry(&self.index, path) else {
            return Ok(None);
        };
        if !entry.link_in_data || entry.size > MAX_LINK_TARGET {
            return Ok(entry.link_target.clone());
        }
        // Cíl uložený jako data položky (RAR 1.5–4.x z Unixu).
        let mut target = Vec::new();
        std::io::Read::read_to_end(&mut self.open_entry(entry)?, &mut target)?;
        Ok(Some(String::from_utf8_lossy(&target).into_owned()))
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
    use rar_rs::{ArchiveVersion, ArchiveWriter, EntryWriteOptions, SolidMode, WriterOptions};
    use std::fs;
    use std::io::Read;

    /// Vytvoří RAR archiv (a.txt, pod/b.txt, pod/c.bin) se zadanými volbami.
    fn create_rar(tag: &str, options: WriterOptions) -> (PathBuf, PathBuf) {
        let base = std::env::temp_dir().join(format!("salcore-rar-{}-{}", tag, std::process::id()));
        let _ = fs::remove_dir_all(&base);
        fs::create_dir_all(&base).unwrap();
        let path = base.join("test.rar");
        let mut writer = ArchiveWriter::create_with(&path, options).unwrap();
        let entry = EntryWriteOptions::new();
        writer.add_bytes("a.txt", b"obsah a", entry).unwrap();
        writer.add_bytes("pod/b.txt", b"tajny obsah b", entry).unwrap();
        let big: Vec<u8> = (0..700_000u32).map(|i| (i % 253) as u8).collect();
        writer.add_bytes("pod/c.bin", &big, entry).unwrap();
        writer.finish().unwrap();
        (base, path)
    }

    /// Přečte celý soubor z VFS.
    fn read_all(vfs: &dyn Vfs, path: &str) -> SalResult<Vec<u8>> {
        let mut reader = vfs.open_read(path)?;
        let mut data = Vec::new();
        reader.read_to_end(&mut data).map_err(SalError::from)?;
        Ok(data)
    }

    #[test]
    fn test_rar5_solid_plain() {
        let (base, path) = create_rar("plain", WriterOptions::new().solid_mode(SolidMode::Continuous));
        assert_eq!(archive::probe_archive(&path), Some(VfsKind::Rar));
        let vfs = RarFs::open(&path, None).unwrap();
        assert!(!vfs.has_encrypted());
        let root: Vec<String> = vfs.list("/").unwrap().into_iter().map(|item| item.name).collect();
        assert_eq!(root, vec!["a.txt", "pod"]);
        // Pořadí archivu (pokračování solidního dekodéru) i zpět.
        assert_eq!(read_all(&vfs, "/a.txt").unwrap(), b"obsah a");
        assert_eq!(read_all(&vfs, "/pod/b.txt").unwrap(), b"tajny obsah b");
        assert_eq!(read_all(&vfs, "/pod/c.bin").unwrap().len(), 700_000);
        assert_eq!(read_all(&vfs, "/a.txt").unwrap(), b"obsah a");
        // Dva otevřené streamy najednou nesmí čekat jeden na druhý.
        let mut first = vfs.open_read("/a.txt").unwrap();
        let mut second = vfs.open_read("/pod/b.txt").unwrap();
        let mut text = String::new();
        second.read_to_string(&mut text).unwrap();
        first.read_to_string(&mut text).unwrap();
        assert_eq!(text, "tajny obsah bobsah a");
        fs::remove_dir_all(&base).unwrap();
    }

    #[test]
    fn test_rar5_encrypted_content_and_headers() {
        // Šifrovaný obsah: výpis bez hesla, čtení s heslem.
        let (base, path) = create_rar("aes", WriterOptions::new().password("heslo123"));
        let vfs = RarFs::open(&path, None).unwrap();
        assert!(vfs.has_encrypted());
        assert_eq!(vfs.list("/pod").unwrap()[0].encryption, ItemEncryption::Aes256);
        assert_eq!(read_all(&vfs, "/pod/b.txt").unwrap_err(), SalError::PasswordRequired);
        vfs.set_password(Some("spatne"));
        assert_eq!(read_all(&vfs, "/pod/b.txt").unwrap_err(), SalError::InvalidPassword);
        vfs.set_password(Some("heslo123"));
        assert_eq!(read_all(&vfs, "/pod/b.txt").unwrap(), b"tajny obsah b");
        fs::remove_dir_all(&base).unwrap();

        // Šifrované hlavičky: bez hesla ani výpis.
        let (base, path) = create_rar("hp", WriterOptions::new().password("heslo123").encrypt_headers(true));
        assert_eq!(RarFs::open(&path, None).err(), Some(SalError::PasswordRequired));
        assert_eq!(RarFs::open(&path, Some("spatne")).err(), Some(SalError::InvalidPassword));
        let vfs = RarFs::open(&path, Some("heslo123")).unwrap();
        assert!(vfs.has_encrypted());
        assert_eq!(read_all(&vfs, "/pod/c.bin").unwrap().len(), 700_000);
        fs::remove_dir_all(&base).unwrap();
    }

    #[test]
    fn test_probe_encryption() {
        let (base, path) = create_rar("probe", WriterOptions::new().password("heslo123"));
        let probe = archive::probe_encryption(&path).1.unwrap();
        assert_eq!((probe.summary.aes256, probe.summary.plain, probe.summary.kind), (3, 0, VfsKind::Rar.as_i32() as u32));
        fs::remove_dir_all(&base).unwrap();
        // Šifrované hlavičky RAR5: jen metoda hlaviček.
        let (base, path) = create_rar("probe-hp", WriterOptions::new().password("heslo123").encrypt_headers(true));
        assert_eq!(archive::probe_encryption(&path).1.unwrap().summary.names_encryption, ItemEncryption::Aes256 as u32);
        fs::remove_dir_all(&base).unwrap();
        // Bez hesla: nešifrované soubory jako příklady.
        let (base, path) = create_rar("probe-plain", WriterOptions::new());
        let probe = archive::probe_encryption(&path).1.unwrap();
        assert_eq!(probe.summary.plain, 3);
        assert_eq!(probe.plain_examples, vec!["a.txt", "pod/b.txt", "pod/c.bin"]);
        fs::remove_dir_all(&base).unwrap();
    }

    #[test]
    fn test_rar4_encrypted() {
        let options = WriterOptions::new().compression(ArchiveVersion::V29).password("heslo123");
        let (base, path) = create_rar("rar4", options);
        let vfs = RarFs::open(&path, None).unwrap();
        assert_eq!(vfs.list("/").unwrap()[0].encryption, ItemEncryption::Aes128);
        vfs.set_password(Some("heslo123"));
        assert_eq!(read_all(&vfs, "/a.txt").unwrap(), b"obsah a");
        assert_eq!(read_all(&vfs, "/pod/c.bin").unwrap().len(), 700_000);
        fs::remove_dir_all(&base).unwrap();
    }
}
