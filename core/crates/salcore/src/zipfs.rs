// SPDX-FileCopyrightText: 2026 Open Samandarin Authors
// SPDX-License-Identifier: GPL-2.0-or-later

//! ZIP archiv jako virtuální souborový systém (jen pro čtení).
//!
//! Podporuje zaheslované archivy: AES-128/192/256 (WinZip AE-1/AE-2)
//! i starší ZipCrypto. Výpis obsahu heslo nepotřebuje (metadata nejsou
//! šifrovaná), heslo se vyžaduje až při čtení obsahu šifrované položky –
//! bez hesla vrací jádro `PasswordRequired`, s chybným `InvalidPassword`.
//!
//! Archiv (centrální adresář) se čte jednou při otevření: metadata položek
//! (jméno, velikost, čas, šifrování) jdou do indexu – výpis adresáře ani
//! test existence pak archiv nečtou – a naparsovaný archiv si VFS drží.
//! Pro čtení obsahu dostane každý stream jeho levný klon (sdílená metadata,
//! vlastní pozice v souboru, viz `SharedFile`), takže víc souborů lze číst
//! zároveň bez zámku a bez opakovaného čtení centrálního adresáře.
//! Streamování obsahu používá self-referenční strukturu (ZipFile půjčuje
//! data z ZipArchive), řešenou rozšířením lifetime na heap-allocovaném archivu.

use std::collections::BTreeMap;
use std::fs::File;
use std::io::{self, Read, Seek, SeekFrom};
use std::os::unix::fs::FileExt;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};

use zip::read::{ZipArchive, ZipFile};
use zip::result::{ZipError, ZipResult};

use crate::archive::{self, canonical_entry_name};
use crate::error::{SalError, SalResult};
use crate::vfs::{civil_to_unix, ItemEncryption, Vfs, VfsItem, VfsItemKind, VfsKind, VfsReadStream, VfsWriteStream};

// Konverze chyb ZIP archivu na jednotný typ jádra; chybějící položka se
// hlásí jako NotFound (UI podle ní reaguje), zbylé jako text IO chyby.
impl From<ZipError> for SalError {
    fn from(err: ZipError) -> Self {
        match err {
            ZipError::FileNotFound => SalError::NotFound,
            ZipError::InvalidPassword => SalError::InvalidPassword,
            ZipError::UnsupportedArchive(detail) if detail == ZipError::PASSWORD_REQUIRED => {
                SalError::PasswordRequired
            }
            other => SalError::Io(other.to_string()),
        }
    }
}

/// Čtenář nad sdíleným souborem archivu s vlastní pozicí. Čte přes `pread`
/// (bez sdíleného ukazatele v souboru), takže klony – jeden na každý čtecí
/// stream – se navzájem neovlivňují ani při čtení z více vláken.
#[derive(Clone)]
struct SharedFile {
    file: Arc<File>,
    pos: u64,
}

impl Read for SharedFile {
    fn read(&mut self, buf: &mut [u8]) -> io::Result<usize> {
        let read = self.file.read_at(buf, self.pos)?;
        self.pos += read as u64;
        Ok(read)
    }
}

impl Seek for SharedFile {
    fn seek(&mut self, target: SeekFrom) -> io::Result<u64> {
        // Posun od začátku, od aktuální pozice, nebo od konce souboru.
        let new_pos = match target {
            SeekFrom::Start(offset) => Some(offset),
            SeekFrom::Current(delta) => self.pos.checked_add_signed(delta),
            SeekFrom::End(delta) => self.file.metadata()?.len().checked_add_signed(delta),
        };
        self.pos = new_pos
            .ok_or_else(|| io::Error::new(io::ErrorKind::InvalidInput, crate::i18n::tr("Neplatná pozice v souboru archivu.")))?;
        Ok(self.pos)
    }
}

/// Identifikátor extra pole WinZip AES v hlavičce položky ZIP.
const AES_EXTRA_FIELD_ID: u16 = 0x9901;

/// Najde v extra polích položky pole WinZip AES a vrátí bajt síly klíče
/// (1 = AES-128, 2 = AES-192, 3 = AES-256).
///
/// Extra pole jsou za sebou jdoucí záznamy `id: u16, délka: u16, data`
/// (little endian); data pole AES mají 7 bajtů: verze dodavatele (u16),
/// značka „AE“ (u16), síla klíče (u8) a skutečná kompresní metoda (u16).
/// Poškozený záznam (délka za koncem dat) hledání ukončí.
fn aes_strength(extra: &[u8]) -> Option<u8> {
    let mut rest = extra;
    while rest.len() >= 4 {
        let id = u16::from_le_bytes([rest[0], rest[1]]);
        let len = usize::from(u16::from_le_bytes([rest[2], rest[3]]));
        let data = rest.get(4..4 + len)?;
        if id == AES_EXTRA_FIELD_ID && len >= 7 {
            return Some(data[4]);
        }
        rest = &rest[4 + len..];
    }
    None
}

/// Metoda šifrování položky podle metadat z centrálního adresáře.
///
/// Šifrovaná položka s extra polem WinZip AES je AES dané síly, šifrovaná
/// položka bez něj je tradiční ZipCrypto (silné šifrování PKWARE SES je
/// vzácné a crate `zip` ho stejně neumí, proto se samostatně nerozlišuje).
fn entry_encryption<R: Read>(file: &ZipFile<'_, R>) -> ItemEncryption {
    if !file.encrypted() {
        return ItemEncryption::None;
    }
    match file.extra_data().and_then(aes_strength) {
        Some(1) => ItemEncryption::Aes128,
        Some(2) => ItemEncryption::Aes192,
        Some(3) => ItemEncryption::Aes256,
        _ => ItemEncryption::ZipCrypto,
    }
}

/// Souhrn šifrování souborů ZIP archivu (podklad pro odznak v panelu).
/// Počítají se jen soubory, adresáře šifrované nebývají. Rozložení odpovídá
/// SalZipEncryption v microcommander.h (FFI ho předává beze změny).
#[repr(C)]
#[derive(Debug, Default, Clone, Copy, PartialEq, Eq)]
pub struct EncryptionSummary {
    /// Nešifrované neprázdné soubory (bez symbolických odkazů). Prázdné se
    /// nepočítají: nemají co chránit a některé programy je nešifrují ani
    /// v zaheslovaném archivu.
    pub plain: u32,
    pub zipcrypto: u32,
    pub aes128: u32,
    pub aes192: u32,
    pub aes256: u32,
    /// Nešifrované symbolické odkazy. Do `plain` se nepočítají: položka odkazu
    /// obsahuje jen cestu k cíli, ne data, a programy (např. libarchive) je
    /// nešifrují ani v zaheslovaném archivu – archiv by byl zbytečně „částečně šifrovaný“.
    pub symlinks: u32,
}

impl EncryptionSummary {
    /// Započte jeden soubor archivu (položku, která není adresářem).
    /// - Returns: true, pokud se soubor započetl jako nešifrovaný (`plain`)
    fn add<R: Read>(&mut self, file: &ZipFile<'_, R>) -> bool {
        match entry_encryption(file) {
            ItemEncryption::None if file.is_symlink() => self.symlinks += 1,
            ItemEncryption::None if file.size() > 0 => {
                self.plain += 1;
                return true;
            }
            ItemEncryption::None => {}
            ItemEncryption::ZipCrypto => self.zipcrypto += 1,
            ItemEncryption::Aes128 => self.aes128 += 1,
            ItemEncryption::Aes192 => self.aes192 += 1,
            ItemEncryption::Aes256 => self.aes256 += 1,
        }
        false
    }
}

/// Nejvyšší počet příkladů nešifrovaných souborů ve výsledku zjištění.
const PLAIN_EXAMPLES_LIMIT: usize = 5;

/// Výsledek zjištění šifrování archivu: souhrn podle metod a příklady
/// nešifrovaných neprázdných souborů (nejvýš `PLAIN_EXAMPLES_LIMIT`, v pořadí archivu).
#[derive(Debug, Default, Clone, PartialEq, Eq)]
pub struct EncryptionProbe {
    pub summary: EncryptionSummary,
    pub plain_examples: Vec<String>,
}

/// Zjistí šifrování souborů ZIP archivu bez jeho otevření jako VFS
/// (pro odznak u souboru .zip ve výpisu lokálního adresáře).
///
/// Čte jen centrální adresář a lokální hlavičky položek, obsah souborů ne.
/// Archiv, který nejde přečíst, vrací chybu s popisem problému.
pub fn probe_encryption(archive_path: &Path) -> SalResult<EncryptionProbe> {
    probe_entries(archive_path).map_err(|err| describe_zip_error(archive_path, err))
}

/// Projde položky archivu pro `probe_encryption` (chyby v podobě z crate `zip`).
fn probe_entries(archive_path: &Path) -> ZipResult<EncryptionProbe> {
    let mut archive = ZipArchive::new(File::open(archive_path)?)?;
    let mut probe = EncryptionProbe::default();
    for archive_index in 0..archive.len() {
        let file = archive.by_index_raw(archive_index)?;
        if file.is_dir() {
            continue;
        }
        // Započtený nešifrovaný soubor je i příkladem pro vysvětlení u částečně
        // šifrovaného archivu (prvních PLAIN_EXAMPLES_LIMIT).
        let counted_plain = probe.summary.add(&file);
        if counted_plain && probe.plain_examples.len() < PLAIN_EXAMPLES_LIMIT {
            probe.plain_examples.push(canonical_entry_name(file.name()));
        }
    }
    Ok(probe)
}

/// Velikost záznamu konce archivu (EOCD) bez komentáře a lokátoru ZIP64 v bajtech.
const EOCD_SIZE: u64 = 22;
const ZIP64_LOCATOR_SIZE: u64 = 20;
/// Nejdelší komentář archivu – EOCD leží nejvýš tak daleko od konce souboru.
const MAX_COMMENT_SIZE: u64 = 65535;

/// Problém archivu poznatelný z jeho konce (EOCD) podle specifikace ZIP.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum TailProblem {
    /// Konec archivu (EOCD) chybí – neúplný soubor, nebo vůbec nejde o ZIP.
    MissingEnd,
    /// EOCD uvádí jiný disk než první – archiv rozdělený na víc dílů.
    MultiDisk,
    /// Archiv nad 4 GiB bez lokátoru ZIP64 – pozice a počty v EOCD jsou uříznuté.
    MissingZip64,
}

/// Přečte konec archivu (posledních nejvýš 64 KiB) a pozná typické problémy.
///
/// EOCD je poslední podpis `PK\x05\x06` (za ním už jen komentář archivu);
/// na bajtech 4–7 nese číslo disku a disku se začátkem centrálního adresáře,
/// těsně před ním leží u archivu nad 4 GiB (nebo s víc než 65 535 položkami)
/// lokátor ZIP64 `PK\x06\x07`, který programy bez podpory ZIP64 nezapíšou.
/// - Returns: nalezený problém, nil = konec archivu vypadá v pořádku
fn diagnose_tail(archive_path: &Path) -> io::Result<Option<TailProblem>> {
    let file = File::open(archive_path)?;
    let len = file.metadata()?.len();
    let tail_len = (EOCD_SIZE + MAX_COMMENT_SIZE + ZIP64_LOCATOR_SIZE).min(len);
    let mut tail = vec![0u8; tail_len as usize];
    file.read_exact_at(&mut tail, len - tail_len)?;
    let Some(eocd) = tail.windows(4).rposition(|window| window == b"PK\x05\x06") else {
        return Ok(Some(TailProblem::MissingEnd));
    };
    // Čísla disků (u16) za podpisem; jednodílný archiv má obě nulová.
    if tail.len() >= eocd + 8 && tail[eocd + 4..eocd + 8] != [0, 0, 0, 0] {
        return Ok(Some(TailProblem::MultiDisk));
    }
    let locator = ZIP64_LOCATOR_SIZE as usize;
    let has_locator = eocd >= locator && &tail[eocd - locator..eocd - locator + 4] == b"PK\x06\x07";
    if len > u64::from(u32::MAX) && !has_locator {
        return Ok(Some(TailProblem::MissingZip64));
    }
    Ok(None)
}

/// Převede chybu čtení ZIP archivu na srozumitelný popis problému pro UI
/// (odznak „!“ u souboru .zip a hláška při otevření).
///
/// Chyby souboru (neexistuje, přístup odepřen) zůstávají beze změny; jinak
/// rozhoduje konec archivu (viz `diagnose_tail`), nepodporovaná funkce ZIP,
/// a když nic z toho, obecně poškozená struktura s detailem od crate `zip`.
fn describe_zip_error(archive_path: &Path, err: ZipError) -> SalError {
    use crate::i18n::{tr, trf};
    let detail = err.to_string();
    let message = match (err, diagnose_tail(archive_path).ok().flatten()) {
        (ZipError::Io(io_err), _) => return SalError::from(io_err),
        (_, Some(TailProblem::MissingZip64)) => tr(
            "Archiv je větší než 4 GB, ale chybí mu záznamy ZIP64, které ZIP od této velikosti vyžaduje – program, který ho vytvořil, je nezapsal. Počty a pozice položek v archivu jsou proto uříznuté.",
        ),
        (_, Some(TailProblem::MultiDisk)) => {
            tr("Archiv je rozdělený na více dílů (.z01, .z02…) – takový archiv MicroCommander neotevře.")
        }
        (_, Some(TailProblem::MissingEnd)) => tr(
            "Chybí nebo je poškozený konec archivu (centrální adresář) – soubor je nejspíš neúplný (přerušené stahování či kopírování), nebo to není ZIP.",
        ),
        (ZipError::UnsupportedArchive(reason), None) => trf("Archiv používá nepodporovanou funkci ZIP ({}).", &[&reason]),
        (_, None) => trf("Struktura archivu je poškozená ({}).", &[&detail]),
    };
    SalError::Io(message)
}

/// Jedna položka indexu archivu (metadata z centrálního adresáře).
struct ZipIndexEntry {
    /// Pořadové číslo položky v archivu – podle něj se otevírá obsah
    /// (nezávisle na tom, jak je jméno v archivu zapsané).
    archive_index: usize,
    size: u64,
    mtime: i64,
    kind: VfsItemKind,
    /// Šifrování položky (ZipCrypto nebo AES dané síly).
    encryption: ItemEncryption,
}

/// VFS nad ZIP archivem na disku.
pub struct ZipFs {
    /// Cesta k souboru archivu na lokálním disku.
    archive_path: PathBuf,
    /// Naparsovaný archiv; čtecí streamy si berou jeho klon.
    archive: ZipArchive<SharedFile>,
    /// Index položek podle kanonického jména (sestavený při otevření).
    index: BTreeMap<String, ZipIndexEntry>,
    /// Heslo pro šifrované položky (zadává UI, platí pro celý archiv).
    password: Mutex<Option<String>>,
    /// Archiv obsahuje alespoň jednu šifrovanou položku.
    any_encrypted: bool,
}

impl ZipFs {
    /// Otevře ZIP archiv a sestaví index položek (obsah souborů se nečte).
    /// Archiv, který nejde přečíst, vrací chybu se srozumitelným popisem
    /// problému (viz `describe_zip_error`).
    pub fn open(archive_path: &Path) -> SalResult<ZipFs> {
        Self::read_index(archive_path).map_err(|err| describe_zip_error(archive_path, err))
    }

    /// Načte archiv a sestaví index (chyby v podobě z crate `zip`).
    fn read_index(archive_path: &Path) -> ZipResult<ZipFs> {
        // Ověření, že jde o čitelný ZIP; selže u poškozených souborů hned.
        let file = SharedFile { file: Arc::new(File::open(archive_path)?), pos: 0 };
        let mut archive = ZipArchive::new(file)?;
        let mut index = BTreeMap::new();
        let mut any_encrypted = false;
        for archive_index in 0..archive.len() {
            // Raw přístup čte jen metadata – funguje i u šifrovaných položek bez hesla.
            let file = archive.by_index_raw(archive_index)?;
            let name = canonical_entry_name(file.name());
            if name.is_empty() {
                // Záznam samotného kořene archivu („./“) není položka výpisu.
                continue;
            }
            // Adresář má v archivu jméno zakončené lomítkem a nenese data.
            let is_dir = file.is_dir();
            let encryption = if is_dir { ItemEncryption::None } else { entry_encryption(&file) };
            any_encrypted |= encryption.is_encrypted();
            let entry = ZipIndexEntry {
                archive_index,
                size: if is_dir { 0 } else { file.size() },
                mtime: zip_time_to_unix(file.last_modified().unwrap_or_default()),
                kind: if is_dir { VfsItemKind::Dir } else { VfsItemKind::File },
                encryption,
            };
            // U duplicitních jmen platí poslední záznam (jako při rozbalování).
            index.insert(name, entry);
        }
        Ok(ZipFs {
            archive_path: archive_path.to_path_buf(),
            archive,
            index,
            password: Mutex::new(None),
            any_encrypted,
        })
    }

    /// Aktuální heslo (kopie, aby se zámek nedržel během čtení).
    fn current_password(&self) -> Option<String> {
        self.password.lock().ok().and_then(|guard| guard.clone())
    }
}

/// Stream pro čtení souboru z ZIP archivu.
///
/// ZipFile půjčuje data z ZipArchive, což Rust nedovolí vyjádřit přímo
/// v jedné struktuře. Proto je archiv heap-allocovaný (adresa se při
/// přesunu struktury nemění) a lifetime reference je rozšířena na 'static.
pub struct ZipReadStream {
    // POZOR na pořadí polí: Rust dropuje v pořadí deklarace, takže `file`
    // (půjčená data) se musí uvolnit dříve než vlastnický archiv.
    file: Option<ZipFile<'static, SharedFile>>,
    _archive: Box<ZipArchive<SharedFile>>,
}

impl ZipReadStream {
    /// Otevře položku číslo `index` pro streamované čtení nad vlastním klonem
    /// archivu. Šifrovaná položka (`encrypted`, známo z indexu) se dešifruje
    /// zadaným heslem; bez hesla → PasswordRequired.
    fn open(archive: ZipArchive<SharedFile>, index: usize, encrypted: bool, password: Option<&str>) -> SalResult<ZipReadStream> {
        let mut archive = Box::new(archive);

        // SAFETY: Rozšíření lifetime je bezpečné, protože:
        // 1) archiv je vlastněn touto strukturou (Box) a jeho adresa na hromadě
        //    se při přesunu struktury nemění,
        // 2) ZipFile je uvolněn (drop) dříve než archiv – viz pořadí polí,
        // 3) nikdo jiný nemá k archivu přístup, dokud stream žije.
        let zip_file = unsafe {
            let archive_ref: &'static mut ZipArchive<SharedFile> =
                &mut *(&mut *archive as *mut ZipArchive<SharedFile>);
            // Heslo předáme jen šifrované položce; nešifrovanou čteme normálně.
            match (encrypted, password) {
                (true, Some(password)) => archive_ref.by_index_decrypt(index, password.as_bytes())?,
                (true, None) => return Err(SalError::PasswordRequired),
                (false, _) => archive_ref.by_index(index)?,
            }
        };
        Ok(ZipReadStream {
            file: Some(zip_file),
            _archive: archive,
        })
    }
}

impl Read for ZipReadStream {
    fn read(&mut self, buf: &mut [u8]) -> io::Result<usize> {
        // čtení delegujeme na vnitřní ZipFile
        match self.file.as_mut() {
            Some(file) => file.read(buf),
            None => Ok(0),
        }
    }
}
impl VfsReadStream for ZipReadStream {}

/// Převede datum/čas z metadat ZIP na unixový čas UTC (sekundy).
pub fn zip_time_to_unix(date_time: zip::DateTime) -> i64 {
    civil_to_unix(
        i64::from(date_time.year()),
        i64::from(date_time.month()),
        i64::from(date_time.day()),
        i64::from(date_time.hour()),
        i64::from(date_time.minute()),
        i64::from(date_time.second()),
    )
}

impl Vfs for ZipFs {
    fn kind(&self) -> VfsKind {
        VfsKind::Zip
    }

    fn label(&self) -> String {
        self.archive_path
            .file_name()
            .map(|name| name.to_string_lossy().to_string())
            .unwrap_or_else(|| self.archive_path.to_string_lossy().to_string())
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
        // Číst lze jen soubor; adresář (i implikovaný) obsah nemá.
        let entry = archive::find_entry(&self.index, path)
            .filter(|entry| entry.kind == VfsItemKind::File)
            .ok_or(SalError::NotFound)?;
        let password = self.current_password();
        Ok(Box::new(ZipReadStream::open(
            self.archive.clone(),
            entry.archive_index,
            entry.encryption.is_encrypted(),
            password.as_deref(),
        )?))
    }

    fn open_write(&self, _path: &str, _size_hint: Option<u64>) -> SalResult<Box<dyn VfsWriteStream>> {
        Err(SalError::Io(crate::i18n::tr(
            "Do otevřeného ZIP archivu nelze zapisovat (jen pro čtení).",
        )))
    }

    fn mkdir(&self, _path: &str) -> SalResult<()> {
        Err(SalError::Io(crate::i18n::tr(
            "Do otevřeného ZIP archivu nelze zapisovat (jen pro čtení).",
        )))
    }

    fn delete(&self, _path: &str, _recursive: bool) -> SalResult<()> {
        Err(SalError::Io(crate::i18n::tr(
            "Z otevřeného ZIP archivu nelze mazat (jen pro čtení).",
        )))
    }

    fn rename(&self, _path: &str, _new_name: &str) -> SalResult<()> {
        Err(SalError::Io(crate::i18n::tr(
            "V otevřeném ZIP archivu nelze přejmenovávat (jen pro čtení).",
        )))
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
        if let Ok(mut guard) = self.password.lock() {
            *guard = password.map(str::to_string);
        }
        true
    }

    fn has_encrypted(&self) -> bool {
        self.any_encrypted
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;
    use std::io::Write;

    /// Vytvoří testovací ZIP archiv: a.txt, pod/b.txt
    fn prepare_zip() -> (PathBuf, PathBuf) {
        let base = std::env::temp_dir().join(format!("salcore-zip-{}", std::process::id()));
        let _ = fs::remove_dir_all(&base);
        fs::create_dir_all(&base).unwrap();
        let zip_path = base.join("test.zip");
        let file = File::create(&zip_path).unwrap();
        let mut writer = zip::ZipWriter::new(file);
        let options: zip::write::SimpleFileOptions = Default::default();
        writer.start_file("a.txt", options).unwrap();
        writer.write_all(b"obsah a").unwrap();
        writer.start_file("pod/b.txt", options).unwrap();
        writer.write_all(b"obsah b").unwrap();
        writer.finish().unwrap();
        (base, zip_path)
    }

    /// Archiv s vlastními záznamy adresářů (tak je píše většina programů
    /// i `pack_zip`): adresář musí být ve výpisu adresářem, i prázdný,
    /// a jména zapsaná s „./“ nebo zpětnými lomítky se čtou.
    #[test]
    fn test_zip_directory_entries() {
        let base = std::env::temp_dir().join(format!("salcore-zipdirs-{}", std::process::id()));
        let _ = fs::remove_dir_all(&base);
        fs::create_dir_all(&base).unwrap();
        let zip_path = base.join("dirs.zip");
        let mut writer = zip::ZipWriter::new(File::create(&zip_path).unwrap());
        let options: zip::write::SimpleFileOptions = Default::default();
        writer.add_directory("pod", options).unwrap();
        writer.start_file("pod/b.txt", options).unwrap();
        writer.write_all(b"obsah b").unwrap();
        writer.add_directory("prazdny", options).unwrap();
        writer.start_file("./tecka/c.txt", options).unwrap();
        writer.write_all(b"obsah c").unwrap();
        writer.start_file("win\\d.txt", options).unwrap();
        writer.write_all(b"obsah d").unwrap();
        writer.finish().unwrap();

        let vfs = ZipFs::open(&zip_path).unwrap();
        let root: Vec<(String, VfsItemKind)> =
            vfs.list("/").unwrap().into_iter().map(|item| (item.name, item.kind)).collect();
        let dir = |name: &str| (name.to_string(), VfsItemKind::Dir);
        assert_eq!(root, vec![dir("pod"), dir("prazdny"), dir("tecka"), dir("win")]);
        assert!(vfs.is_dir("/prazdny").unwrap());
        assert!(vfs.list("/prazdny").unwrap().is_empty());
        assert!(vfs.exists("/tecka/c.txt").unwrap());
        assert!(!vfs.exists("/neni").unwrap());
        // Adresář nelze číst jako soubor.
        assert!(vfs.open_read("/pod").is_err());
        for (path, expected) in [("/pod/b.txt", "obsah b"), ("/tecka/c.txt", "obsah c"), ("/win/d.txt", "obsah d")] {
            let mut content = String::new();
            vfs.open_read(path).unwrap().read_to_string(&mut content).unwrap();
            assert_eq!(content, expected);
        }
        fs::remove_dir_all(&base).unwrap();
    }

    /// Metoda šifrování se rozliší podle extra pole AES (ZipCrypto, AES-128,
    /// AES-256) a souhrn archivu započte i nešifrované soubory; prázdný
    /// nešifrovaný soubor se do nešifrovaných nepočítá.
    #[test]
    fn test_zip_encryption_methods() {
        let base = std::env::temp_dir().join(format!("salcore-zipenc-{}", std::process::id()));
        let _ = fs::remove_dir_all(&base);
        fs::create_dir_all(&base).unwrap();
        let zip_path = base.join("mix.zip");
        let mut writer = zip::ZipWriter::new(File::create(&zip_path).unwrap());
        // ZipCrypto zpřístupňuje crate `zip` jen přes rozšíření FileOptionsExt.
        use zip::unstable::write::FileOptionsExt;
        let plain: zip::write::SimpleFileOptions = Default::default();
        writer.start_file("zc.txt", plain.with_deprecated_encryption(b"heslo")).unwrap();
        writer.write_all(b"obsah zc").unwrap();
        writer.start_file("aes128.txt", plain.with_aes_encryption(zip::AesMode::Aes128, "heslo")).unwrap();
        writer.write_all(b"obsah 128").unwrap();
        writer.start_file("aes256.txt", plain.with_aes_encryption(zip::AesMode::Aes256, "heslo")).unwrap();
        writer.write_all(b"obsah 256").unwrap();
        writer.start_file("plain.txt", plain).unwrap();
        writer.write_all(b"obsah").unwrap();
        writer.start_file("empty.txt", plain).unwrap();
        writer.add_directory("pod", plain).unwrap();
        writer.add_symlink("odkaz", "plain.txt", plain).unwrap();
        writer.finish().unwrap();

        let vfs = ZipFs::open(&zip_path).unwrap();
        let encryption_of = |name: &str| {
            vfs.list("/").unwrap().into_iter().find(|item| item.name == name).unwrap().encryption
        };
        assert_eq!(encryption_of("zc.txt"), ItemEncryption::ZipCrypto);
        assert_eq!(encryption_of("aes128.txt"), ItemEncryption::Aes128);
        assert_eq!(encryption_of("aes256.txt"), ItemEncryption::Aes256);
        assert_eq!(encryption_of("plain.txt"), ItemEncryption::None);
        assert_eq!(encryption_of("pod"), ItemEncryption::None);

        let probe = probe_encryption(&zip_path).unwrap();
        // Nešifrovaný symbolický odkaz se počítá zvlášť, ne mezi nešifrované soubory.
        assert_eq!(probe.summary, EncryptionSummary { plain: 1, zipcrypto: 1, aes128: 1, aes192: 0, aes256: 1, symlinks: 1 });
        assert_eq!(probe.plain_examples, vec!["plain.txt".to_string()]);
        fs::remove_dir_all(&base).unwrap();
    }

    /// Konec archivu: nad 4 GiB bez lokátoru ZIP64 → chybí ZIP64; s lokátorem
    /// nebo malý v pořádku; nenulové číslo disku → víc dílů; bez EOCD → chybí konec.
    /// Velký soubor je řídký (zapíše se jen konec), na disku nezabírá místo.
    #[test]
    fn test_diagnose_tail() {
        let base = std::env::temp_dir().join(format!("salcore-ziptail-{}", std::process::id()));
        let _ = fs::remove_dir_all(&base);
        fs::create_dir_all(&base).unwrap();
        // Konec archivu: EOCD (podpis + 18 bajtů, první dva u16 = čísla disků)
        // za volitelným lokátorem ZIP64.
        let write_tail = |name: &str, len: u64, with_locator: bool, disk: u8| {
            let path = base.join(name);
            let file = File::create(&path).unwrap();
            let mut tail = Vec::new();
            if with_locator {
                tail.extend_from_slice(b"PK\x06\x07");
                tail.extend_from_slice(&[0; 16]);
            }
            tail.extend_from_slice(b"PK\x05\x06");
            tail.extend_from_slice(&[disk, 0]);
            tail.extend_from_slice(&[0; 16]);
            file.write_all_at(&tail, len - tail.len() as u64).unwrap();
            path
        };
        let big = 5 << 30;
        let diagnose = |path: PathBuf| diagnose_tail(&path).unwrap();
        assert_eq!(diagnose(write_tail("bez.zip", big, false, 0)), Some(TailProblem::MissingZip64));
        assert_eq!(diagnose(write_tail("s.zip", big, true, 0)), None);
        assert_eq!(diagnose(write_tail("maly.zip", 4096, false, 0)), None);
        assert_eq!(diagnose(write_tail("dily.zip", 4096, false, 1)), Some(TailProblem::MultiDisk));
        let plain = base.join("text.zip");
        fs::write(&plain, b"tohle neni zip").unwrap();
        assert_eq!(diagnose(plain), Some(TailProblem::MissingEnd));
        fs::remove_dir_all(&base).unwrap();
    }

    /// Soubor, který není ZIP, hlásí srozumitelný popis (neúplný / není ZIP).
    #[test]
    fn test_describe_zip_error_for_non_zip() {
        let base = std::env::temp_dir().join(format!("salcore-zipbad-{}", std::process::id()));
        let _ = fs::remove_dir_all(&base);
        fs::create_dir_all(&base).unwrap();
        let path = base.join("text.zip");
        fs::write(&path, b"tohle neni zip").unwrap();
        let message = ZipFs::open(&path).err().unwrap().to_string();
        assert!(message.contains("není ZIP"), "{message}");
        assert!(probe_encryption(&path).is_err());
        fs::remove_dir_all(&base).unwrap();
    }

    /// Hledání pole AES v extra polích přeskočí cizí pole a přežije poškozená data.
    #[test]
    fn test_aes_strength_parsing() {
        // Pole 0x5455 (časová razítka, 5 bajtů) a za ním pole AES se silou 2.
        let extra = [0x55, 0x54, 5, 0, 1, 2, 3, 4, 5, 0x01, 0x99, 7, 0, 2, 0, b'A', b'E', 2, 8, 0];
        assert_eq!(aes_strength(&extra), Some(2));
        // Bez pole AES, s délkou za koncem dat a prázdná data.
        assert_eq!(aes_strength(&extra[..9]), None);
        assert_eq!(aes_strength(&[0x01, 0x99, 50, 0, 1]), None);
        assert_eq!(aes_strength(&[]), None);
    }

    #[test]
    fn test_zip_list_and_read() {
        let (base, zip_path) = prepare_zip();
        let vfs = ZipFs::open(&zip_path).unwrap();
        let items = vfs.list("/").unwrap();
        let names: Vec<&str> = items.iter().map(|item| item.name.as_str()).collect();
        assert!(names.contains(&"a.txt"));
        assert!(names.contains(&"pod"));

        let sub = vfs.list("/pod").unwrap();
        assert_eq!(sub.len(), 1);
        assert_eq!(sub[0].name, "b.txt");
        assert_eq!(sub[0].size, 7);

        // Streamované přečtení obsahu.
        let mut reader = vfs.open_read("/pod/b.txt").unwrap();
        let mut content = String::new();
        reader.read_to_string(&mut content).unwrap();
        assert_eq!(content, "obsah b");

        // Existence a adresářový test.
        assert!(vfs.exists("/a.txt").unwrap());
        assert!(vfs.is_dir("/pod").unwrap());
        assert!(!vfs.is_dir("/a.txt").unwrap());

        // Operace zápisu selžou – archiv je jen pro čtení.
        assert!(!vfs.writable());
        assert!(vfs.mkdir("/novy").is_err());

        fs::remove_dir_all(&base).unwrap();
    }
}
