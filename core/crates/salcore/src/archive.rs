// SPDX-FileCopyrightText: 2026 Open Samandarin Authors
// SPDX-License-Identifier: GPL-2.0-or-later

//! Společné pomůcky archivních VFS (ZIP, TAR, 7z, RAR, samostatný gzip).
//!
//! Archivy s více položkami (ZIP, TAR, 7z, RAR) si při otevření sestaví
//! index položek setříděný podle kanonického jména uvnitř archivu (`pod/b.txt`). Výpis adresáře, test
//! existence i test adresáře se pak řeší jen nad indexem – bez čtení archivu.
//! Adresář nemusí mít v archivu vlastní záznam: stačí, že pod ním leží
//! nějaká položka (implikovaný adresář).

use std::collections::BTreeMap;
use std::fs::File;
use std::io::Read;
use std::ops::Bound;
use std::path::Path;
use std::sync::Mutex;

use crate::error::{SalError, SalResult};
use crate::gzfs::{GzipFs, GZIP_MAGIC};
use crate::rarfs::RarFs;
use crate::sevenzfs::SevenZipFs;
use crate::tarfs::{probe_tar_format, TarFs};
use crate::vfs::{normalize_vfs_path, ItemEncryption, Vfs, VfsItem, VfsItemKind, VfsKind};
use crate::zipfs::ZipFs;

/// Přípony, podle kterých hledání v archivech vybírá soubory k otevření
/// (formát se pak ověří podle obsahu, viz `open_archive`). Jen podle přípony,
/// aby se kvůli detekci nemusel otevírat každý soubor na disku. Nový formát
/// archivu patří sem i do `probe_archive`.
const ARCHIVE_EXTENSIONS: [&str; 7] = [".zip", ".jar", ".tar", ".tgz", ".gz", ".7z", ".rar"];

/// Magické bajty na začátku souboru 7z.
const SEVEN_ZIP_SIGNATURE: [u8; 6] = [0x37, 0x7A, 0xBC, 0xAF, 0x27, 0x1C];
/// Společný začátek podpisu RAR 1.5–4.x (`Rar!\x1a\x07\x00`) i RAR5 (`Rar!\x1a\x07\x01\x00`).
const RAR_SIGNATURE_PREFIX: [u8; 6] = [0x52, 0x61, 0x72, 0x21, 0x1A, 0x07];

/// Má jméno souboru příponu archivu? Bez ohledu na velikost písmen; samotná
/// přípona bez jména se nepočítá.
pub(crate) fn is_archive_name(name: &str) -> bool {
    let name = name.as_bytes();
    ARCHIVE_EXTENSIONS.iter().any(|extension| {
        name.len() > extension.len() && name[name.len() - extension.len()..].eq_ignore_ascii_case(extension.as_bytes())
    })
}

/// Pozná archiv podle obsahu souboru: ZIP podle magických bajtů `PK\x03\x04`,
/// 7z a RAR podle podpisu na začátku, TAR / TAR.GZ podle hlavičky, gzip bez
/// TAR uvnitř jako samostatný gzip. Nečitelný soubor a cokoli jiného = `None`.
pub(crate) fn probe_archive(path: &Path) -> Option<VfsKind> {
    // Krátký soubor přečte jen svou délku – podpis se pak nenajde.
    let mut head = Vec::with_capacity(8);
    if let Ok(file) = File::open(path) {
        let _ = file.take(8).read_to_end(&mut head);
        if head.starts_with(&[0x50, 0x4B, 0x03, 0x04]) {
            return Some(VfsKind::Zip);
        }
        if head.starts_with(&SEVEN_ZIP_SIGNATURE) {
            return Some(VfsKind::SevenZip);
        }
        // Za společným začátkem následuje 0x00 (RAR 1.5–4.x), nebo 0x01 0x00 (RAR5).
        if head.starts_with(&RAR_SIGNATURE_PREFIX) && (head.get(6) == Some(&0) || head.get(6..8) == Some(&[1, 0])) {
            return Some(VfsKind::Rar);
        }
    }
    match probe_tar_format(path) {
        Ok(Some(_)) => Some(VfsKind::Tar),
        // Gzip, který TAR neobsahuje, je samostatný komprimovaný soubor.
        _ => head.starts_with(&GZIP_MAGIC).then_some(VfsKind::Gzip),
    }
}

/// Otevře soubor jako archivní VFS podle jeho obsahu; `Ok(None)` = soubor
/// archiv není, chyba = archiv je poškozený nebo nečitelný (u 7z a RAR se
/// šifrovanými hlavičkami bez hesla `PasswordRequired`).
pub(crate) fn open_archive(path: &Path) -> SalResult<Option<Box<dyn Vfs>>> {
    open_archive_with_password(path, None)
}

/// Jako `open_archive`, s heslem pro 7z a RAR (nutné u šifrovaných hlaviček,
/// jinak se uloží pro čtení šifrovaných položek). ZIP a TAR heslo při
/// otevření nepotřebují – ZIP ho dostane přes `Vfs::set_password`.
pub(crate) fn open_archive_with_password(path: &Path, password: Option<&str>) -> SalResult<Option<Box<dyn Vfs>>> {
    let vfs: Box<dyn Vfs> = match probe_archive(path) {
        Some(VfsKind::Zip) => Box::new(ZipFs::open(path)?),
        Some(VfsKind::Tar) => Box::new(TarFs::open(path)?),
        Some(VfsKind::SevenZip) => Box::new(SevenZipFs::open(path, password)?),
        Some(VfsKind::Rar) => Box::new(RarFs::open(path, password)?),
        Some(VfsKind::Gzip) => Box::new(GzipFs::open(path)?),
        _ => return Ok(None),
    };
    // ZIP heslo při otevření nepotřebuje – dostane ho pro čtení šifrovaných
    // položek (7z a RAR si heslo uloží samy při otevření).
    if vfs.kind() == VfsKind::Zip {
        vfs.set_password(password);
    }
    Ok(Some(vfs))
}

/// Souhrn šifrování souborů archivu (podklad pro odznak u souboru archivu
/// v panelu). Počítají se jen soubory, adresáře šifrované nebývají.
/// Rozložení odpovídá SalArchiveEncryption v microcommander.h (FFI ho předává beze změny).
#[repr(C)]
#[derive(Debug, Default, Clone, Copy, PartialEq, Eq)]
pub struct EncryptionSummary {
    /// Nešifrované neprázdné soubory (bez symbolických odkazů). Prázdné se
    /// nepočítají: nemají co chránit a některé programy je nešifrují ani
    /// v zaheslovaném archivu.
    pub plain: u32,
    /// Slabě šifrované soubory (ZipCrypto, stará šifra RAR 1.5/2.0).
    pub zipcrypto: u32,
    pub aes128: u32,
    pub aes192: u32,
    pub aes256: u32,
    /// Nešifrované symbolické odkazy. Do `plain` se nepočítají: položka odkazu
    /// obsahuje jen cestu k cíli, ne data, a programy (např. libarchive) je
    /// nešifrují ani v zaheslovaném archivu – archiv by byl zbytečně „částečně šifrovaný“.
    pub symlinks: u32,
    /// Šifrované hlavičky (7z, RAR): kód metody (`ItemEncryption` jako číslo,
    /// např. 4 = AES-256), 0 = jména souborů jsou vidět. Bez hesla pak nejde
    /// nic spočítat – počty výše zůstávají nulové.
    pub names_encryption: u32,
    /// Druh archivu (`VfsKind::as_i32`, SAL_VFS_* v hlavičce).
    pub kind: u32,
}

/// Nejvyšší počet příkladů nešifrovaných souborů ve výsledku zjištění.
pub(crate) const PLAIN_EXAMPLES_LIMIT: usize = 5;

/// Výsledek zjištění šifrování archivu: souhrn podle metod a příklady
/// nešifrovaných neprázdných souborů (nejvýš `PLAIN_EXAMPLES_LIMIT`, v pořadí archivu).
#[derive(Debug, Default, Clone, PartialEq, Eq)]
pub struct EncryptionProbe {
    pub summary: EncryptionSummary,
    pub plain_examples: Vec<String>,
}

impl EncryptionProbe {
    /// Započte jeden soubor archivu (položku, která není adresářem). Nešifrovaný
    /// neprázdný soubor je i příkladem pro vysvětlení u částečně šifrovaného
    /// archivu (prvních `PLAIN_EXAMPLES_LIMIT`; jméno se upraví jen u nich).
    ///
    /// Parametry:
    /// - `raw_name` – jméno položky tak, jak je v archivu,
    /// - `encryption` – šifrování souboru,
    /// - `size` – rozbalená velikost,
    /// - `symlink` – položka je symbolický odkaz.
    pub(crate) fn add(&mut self, raw_name: &str, encryption: ItemEncryption, size: u64, symlink: bool) {
        let summary = &mut self.summary;
        match encryption {
            ItemEncryption::None if symlink => summary.symlinks += 1,
            ItemEncryption::None if size > 0 => {
                summary.plain += 1;
                if self.plain_examples.len() < PLAIN_EXAMPLES_LIMIT {
                    self.plain_examples.push(canonical_entry_name(raw_name));
                }
            }
            ItemEncryption::None => {}
            ItemEncryption::ZipCrypto => summary.zipcrypto += 1,
            ItemEncryption::Aes128 => summary.aes128 += 1,
            ItemEncryption::Aes192 => summary.aes192 += 1,
            ItemEncryption::Aes256 => summary.aes256 += 1,
        }
    }
}

/// Druh archivu podle přípony jména (jiný než ZIP); None = jiná přípona.
fn archive_kind_by_name(path: &Path) -> Option<VfsKind> {
    let name = path.file_name()?.to_string_lossy().to_lowercase();
    [(".tar.gz", VfsKind::Tar), (".tgz", VfsKind::Tar), (".tar", VfsKind::Tar), (".gz", VfsKind::Gzip), (".7z", VfsKind::SevenZip), (".rar", VfsKind::Rar)]
        .iter()
        .find(|(extension, _)| name.ends_with(extension))
        .map(|(_, kind)| *kind)
}

/// Zjistí šifrování archivu na disku bez jeho otevření jako VFS (pro odznak
/// u souboru archivu ve výpisu lokálního adresáře). Čte jen hlavičky, obsah
/// souborů ne. TAR a samostatný gzip šifrování nemají – souhrn je prázdný
/// (bez hesla).
///
/// - Returns: druh archivu (podle podpisu, u poškozeného podle přípony, jinak
///   ZIP – i při chybě, aby UI vědělo, zda nabídnout rozbalení nástrojem ZIP)
///   a souhrn, nebo chybu s popisem problému archivu, který nejde přečíst
pub fn probe_encryption(path: &Path) -> (VfsKind, SalResult<EncryptionProbe>) {
    let signature = probe_archive(path);
    let kind = signature.or_else(|| archive_kind_by_name(path)).unwrap_or(VfsKind::Zip);
    let result = match (signature, kind) {
        // Přípona jiného formátu bez jeho podpisu: poškozený nebo neúplný soubor.
        (None, VfsKind::SevenZip | VfsKind::Rar | VfsKind::Tar | VfsKind::Gzip) => {
            let format = match kind {
                VfsKind::SevenZip => "7z",
                VfsKind::Rar => "RAR",
                VfsKind::Tar => "TAR",
                _ => "gzip",
            };
            Err(SalError::Io(crate::i18n::trf("Soubor není platný archiv {} – je poškozený nebo neúplný.", &[&format])))
        }
        (_, VfsKind::SevenZip) => crate::sevenzfs::probe_encryption(path),
        (_, VfsKind::Rar) => crate::rarfs::probe_encryption(path),
        (_, VfsKind::Tar | VfsKind::Gzip) => Ok(EncryptionProbe::default()),
        // ZIP (i bez podpisu – popis zná typické problémy ZIPu).
        _ => crate::zipfs::probe_encryption(path),
    };
    let result = result.map(|mut probe| {
        probe.summary.kind = kind.as_i32() as u32;
        probe
    });
    (kind, result)
}

/// Chyba zápisu do archivu otevřeného jen pro čtení (7z, RAR).
pub(crate) fn readonly_error() -> SalError {
    SalError::Io(crate::i18n::tr("Otevřený archiv je jen pro čtení – nelze do něj zapisovat ani v něm mazat a přejmenovávat."))
}

/// Heslo archivu zadané uživatelem (platí pro celý archiv); prázdné heslo
/// znamená „bez hesla“.
#[derive(Default)]
pub(crate) struct PasswordSlot(Mutex<Option<String>>);

impl PasswordSlot {
    /// - Parameter password: počáteční heslo (None nebo prázdné = bez hesla)
    pub(crate) fn new(password: Option<&str>) -> PasswordSlot {
        let slot = PasswordSlot::default();
        slot.set(password);
        slot
    }

    /// Aktuální heslo (kopie, aby se zámek nedržel během čtení).
    pub(crate) fn get(&self) -> Option<String> {
        self.0.lock().ok().and_then(|guard| guard.clone())
    }

    /// Nastaví heslo (None nebo prázdné = zapomenout).
    pub(crate) fn set(&self, password: Option<&str>) {
        if let Ok(mut guard) = self.0.lock() {
            *guard = password.filter(|password| !password.is_empty()).map(str::to_string);
        }
    }
}

/// Popisek archivního VFS pro titulek panelu: jméno souboru archivu
/// (cesta celá, pokud jméno nemá).
pub(crate) fn archive_label(archive_path: &Path) -> String {
    archive_path
        .file_name()
        .map(|name| name.to_string_lossy().to_string())
        .unwrap_or_else(|| archive_path.to_string_lossy().to_string())
}

/// Kanonické jméno položky archivu: oddělovače `/`, bez prázdných složek,
/// bez `.` a `..` (ochrana před cestami mířícími ven z archivu) a bez
/// lomítek na začátku a na konci. Záznam samotného kořene (`./`) dá prázdný
/// řetězec – takovou položku volající do indexu nezařazuje.
pub(crate) fn canonical_entry_name(raw: &str) -> String {
    // Jméno končí prvním NUL (zbytek je výplň nebo podvržená data).
    let raw = raw.split('\0').next().unwrap_or("");
    raw.split(['/', '\\'])
        .filter(|part| !part.is_empty() && *part != "." && *part != "..")
        .collect::<Vec<_>>()
        .join("/")
}

/// Převede cestu VFS na jméno položky v indexu (kořen = prázdný řetězec).
fn inner_name_of(path: &str) -> String {
    normalize_vfs_path(path).trim_start_matches('/').to_string()
}

/// Prefix jmen všech položek ležících pod adresářem (kořen = prázdný prefix).
fn inner_prefix_of(path: &str) -> String {
    let name = inner_name_of(path);
    if name.is_empty() {
        name
    } else {
        name + "/"
    }
}

/// Položky indexu, jejichž jméno začíná prefixem. Index je setříděný, takže
/// stačí souvislý úsek od prefixu – O(log n + počet položek pod adresářem).
fn entries_under<'a, T>(
    index: &'a BTreeMap<String, T>,
    prefix: &'a str,
) -> impl Iterator<Item = (&'a str, &'a T)> {
    index
        .range::<str, _>((Bound::Included(prefix), Bound::Unbounded))
        .take_while(move |(name, _)| name.starts_with(prefix))
        .map(move |(name, entry)| (&name[prefix.len()..], entry))
}

/// Výpis přímých potomků adresáře `path` z indexu archivu.
///
/// Parametry:
/// - `index` – index položek podle kanonického jména,
/// - `path` – cesta VFS vypisovaného adresáře,
/// - `to_item` – převod záznamu indexu na položku výpisu (dostane jméno
///   bez cesty a záznam).
///
/// Položky ležící hlouběji přidají svůj nejbližší adresář jako implikovaný
/// (bez data a velikosti); vlastní záznam adresáře má přednost.
pub(crate) fn list_dir<T>(
    index: &BTreeMap<String, T>,
    path: &str,
    to_item: impl Fn(&str, &T) -> VfsItem,
) -> Vec<VfsItem> {
    let prefix = inner_prefix_of(path);
    let mut items: BTreeMap<&str, VfsItem> = BTreeMap::new();
    for (rest, entry) in entries_under(index, &prefix) {
        match rest.find('/') {
            Some(slash_index) => {
                // Cesta vede hlouběji – přímý potomek je adresář. Má přednost
                // i před záznamem téhož jména, který adresářem není (archiv
                // s chybně označeným adresářem by jinak obsah schoval).
                let dir_name = &rest[..slash_index];
                let implied = items.get(dir_name).is_none_or(|item| item.kind != VfsItemKind::Dir);
                if implied {
                    items.insert(dir_name, VfsItem {
                        name: dir_name.to_string(),
                        size: 0,
                        mtime: 0,
                        kind: VfsItemKind::Dir,
                        hidden: dir_name.starts_with('.'),
                        readonly: true,
                        encryption: ItemEncryption::None,
                        link_to_dir: false,
                    });
                }
            }
            None => {
                items.insert(rest, to_item(rest, entry));
            }
        }
    }
    items.into_values().collect()
}

/// Pořadí dat položky pro `Vfs::read_order`: u souboru jeho vlastní, u adresáře
/// (i implikovaného) nejmenší pořadí souborů pod ním – kopie adresáře pak
/// začne tam, kde v archivu začínají jeho data, a solidní archiv se čte
/// jedním průchodem.
///
/// Parametry:
/// - `index` – index položek podle kanonického jména,
/// - `path` – cesta VFS položky,
/// - `order_of` – pořadí dat záznamu (None = záznam bez dat),
/// - `entry_is_dir` – je záznam adresář?
pub(crate) fn read_order<T>(
    index: &BTreeMap<String, T>,
    path: &str,
    order_of: impl Fn(&T) -> Option<u64>,
    entry_is_dir: impl Fn(&T) -> bool,
) -> Option<u64> {
    if let Some(entry) = find_entry(index, path).filter(|entry| !entry_is_dir(entry)) {
        return order_of(entry);
    }
    let prefix = inner_prefix_of(path);
    entries_under(index, &prefix).filter(|(_, entry)| !entry_is_dir(entry)).filter_map(|(_, entry)| order_of(entry)).min()
}

/// Leží pod cestou `path` nějaká položka (adresář bez vlastního záznamu)?
fn has_implied_dir<T>(index: &BTreeMap<String, T>, path: &str) -> bool {
    let prefix = inner_prefix_of(path);
    // Kořen existuje vždy; jinak stačí první položka úseku s prefixem.
    prefix.is_empty() || entries_under(index, &prefix).next().is_some()
}

/// Záznam indexu pro cestu VFS (jen položky s vlastním záznamem v archivu).
pub(crate) fn find_entry<'a, T>(index: &'a BTreeMap<String, T>, path: &str) -> Option<&'a T> {
    index.get(&inner_name_of(path))
}

/// Existuje cesta v archivu – vlastním záznamem, nebo jako adresář
/// implikovaný cestou jiné položky?
pub(crate) fn exists<T>(index: &BTreeMap<String, T>, path: &str) -> bool {
    find_entry(index, path).is_some() || has_implied_dir(index, path)
}

/// Je cesta adresář – podle vlastního záznamu (`entry_is_dir`), nebo implikovaný?
pub(crate) fn is_dir<T>(index: &BTreeMap<String, T>, path: &str, entry_is_dir: impl Fn(&T) -> bool) -> bool {
    find_entry(index, path).is_some_and(entry_is_dir) || has_implied_dir(index, path)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_canonical_entry_name() {
        assert_eq!(canonical_entry_name("./pod/b.txt"), "pod/b.txt");
        assert_eq!(canonical_entry_name("pod/"), "pod");
        assert_eq!(canonical_entry_name("/a//b\\c"), "a/b/c");
        assert_eq!(canonical_entry_name("../../etc/passwd"), "etc/passwd");
        assert_eq!(canonical_entry_name("./"), "");
        assert_eq!(canonical_entry_name("a.txt\0vypln"), "a.txt");
    }

    #[test]
    fn test_list_dir_and_implied_dirs() {
        let mut index: BTreeMap<String, u64> = BTreeMap::new();
        for (name, size) in [("a.txt", 1), ("pod", 0), ("pod/b.txt", 2), ("pod2/hloub/c.txt", 3), ("podobny.txt", 4)] {
            index.insert(name.to_string(), size);
        }
        let to_item = |name: &str, size: &u64| VfsItem {
            name: name.to_string(),
            size: *size,
            mtime: 0,
            // Záznam s nulovou velikostí je v testu adresář.
            kind: if *size == 0 { VfsItemKind::Dir } else { VfsItemKind::File },
            hidden: false,
            readonly: true,
            encryption: ItemEncryption::None,
            link_to_dir: false,
        };
        let root: Vec<(String, VfsItemKind)> =
            list_dir(&index, "/", to_item).into_iter().map(|item| (item.name, item.kind)).collect();
        assert_eq!(
            root,
            vec![
                ("a.txt".to_string(), VfsItemKind::File),
                ("pod".to_string(), VfsItemKind::Dir),
                ("pod2".to_string(), VfsItemKind::Dir),
                ("podobny.txt".to_string(), VfsItemKind::File),
            ]
        );
        // Výpis podadresáře nesmí zahrnout sousedy se stejným začátkem jména.
        let sub: Vec<String> = list_dir(&index, "/pod", to_item).into_iter().map(|item| item.name).collect();
        assert_eq!(sub, vec!["b.txt".to_string()]);
        // Existence a test adresáře: vlastní záznam i implikovaný adresář.
        let entry_is_dir = |size: &u64| *size == 0;
        assert!(exists(&index, "/pod2") && is_dir(&index, "/pod2", entry_is_dir));
        assert!(is_dir(&index, "/pod2/hloub", entry_is_dir));
        assert!(is_dir(&index, "/pod", entry_is_dir));
        assert!(exists(&index, "/podobny.txt") && !is_dir(&index, "/podobny.txt", entry_is_dir));
        assert!(!exists(&index, "/neni"));
        assert!(is_dir(&index, "/", entry_is_dir));

        // Záznam, který adresářem není, ale leží pod ním další položky
        // (chybně označený adresář), se vypíše jako adresář.
        let mut odd: BTreeMap<String, u64> = BTreeMap::new();
        odd.insert("x".to_string(), 5);
        odd.insert("x/y.txt".to_string(), 6);
        let listed: Vec<(String, VfsItemKind)> =
            list_dir(&odd, "/", to_item).into_iter().map(|item| (item.name, item.kind)).collect();
        assert_eq!(listed, vec![("x".to_string(), VfsItemKind::Dir)]);
    }
}
