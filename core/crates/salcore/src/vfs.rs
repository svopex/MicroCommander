// SPDX-FileCopyrightText: 2026 Open Samandarin Authors
// SPDX-License-Identifier: GPL-2.0-or-later

//! Abstrakce virtuálního souborového systému (VFS).
//!
//! Všechna podporovaná úložiště (lokální disk, archivy ZIP/TAR, FTP, SFTP)
//! implementují společný trait `Vfs`. Souborové operace a hledání tak pracují
//! nad libovolnou dvojicí zdroj/cíl – kopírování disk→archiv, FTP→disk atd.
//! je stejný kód, jen s jinými implementacemi streamů.

use std::io::{Read, Write};

use crate::error::{SalError, SalResult};

/// Druh souborového systému; přenáší se přes FFI do UI
/// (např. pro ikonu panelu nebo zakázání zápisu do archivu).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum VfsKind {
    Local,
    Zip,
    Tar,
    Ftp,
    Sftp,
    SevenZip,
    Rar,
    Gzip,
}

impl VfsKind {
    /// Číselná reprezentace pro FFI (konstanty SAL_VFS_* v microcommander.h).
    pub fn as_i32(self) -> i32 {
        match self {
            VfsKind::Local => 1,
            VfsKind::Zip => 2,
            VfsKind::Tar => 3,
            VfsKind::Ftp => 4,
            VfsKind::Sftp => 5,
            VfsKind::SevenZip => 6,
            VfsKind::Rar => 7,
            VfsKind::Gzip => 8,
        }
    }
}

/// Druh položky ve výpisu adresáře.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum VfsItemKind {
    File,
    Dir,
    Link,
}

/// Příznaky položky (bitová maska pro FFI).
pub const ITEM_FLAG_DIR: u32 = 1;
pub const ITEM_FLAG_LINK: u32 = 2;
pub const ITEM_FLAG_HIDDEN: u32 = 4;
pub const ITEM_FLAG_READONLY: u32 = 8;
/// Položka archivu je zašifrovaná (ZipCrypto, starší šifra RAR nebo AES).
pub const ITEM_FLAG_ENCRYPTED: u32 = 16;
/// Metoda šifrování položky archivu jako 3bitové pole od bitu 5:
/// `(flags >> ITEM_ENCRYPTION_SHIFT) & ITEM_ENCRYPTION_MASK` je kód metody
/// (0 = nešifrováno, 1 = ZipCrypto, 2/3/4 = AES-128/192/256).
pub const ITEM_ENCRYPTION_SHIFT: u32 = 5;
pub const ITEM_ENCRYPTION_MASK: u32 = 0x7;

/// Šifrování položky archivu; metoda rozhoduje, jak silná ochrana je.
/// Hodnota varianty je kód metody v příznacích (viz `ITEM_ENCRYPTION_SHIFT`).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub enum ItemEncryption {
    /// Nešifrovaná položka.
    #[default]
    None = 0,
    /// Tradiční ZipCrypto – prolomitelné útokem se známým otevřeným textem
    /// (vede se tak i slabá šifra RAR 1.5/2.0).
    ZipCrypto = 1,
    /// WinZip AES s klíčem 128 bitů.
    Aes128 = 2,
    /// WinZip AES s klíčem 192 bitů.
    Aes192 = 3,
    /// WinZip AES s klíčem 256 bitů.
    Aes256 = 4,
}

impl ItemEncryption {
    /// Je položka zašifrovaná (libovolnou metodou)?
    pub fn is_encrypted(self) -> bool {
        self != ItemEncryption::None
    }

    /// Příznaky pro FFI: obecný příznak šifrování a kód metody v jeho poli.
    pub fn flags(self) -> u32 {
        if self.is_encrypted() {
            ITEM_FLAG_ENCRYPTED | (self as u32) << ITEM_ENCRYPTION_SHIFT
        } else {
            0
        }
    }
}

/// Jedna položka výpisu adresáře – obdoba CFileData z původního
/// Salamandera, zjednodušená na data dostupná ze všech VFS.
#[derive(Debug, Clone)]
pub struct VfsItem {
    /// Jméno bez cesty (UTF-8).
    pub name: String,
    /// Velikost souboru v bajtech; u adresářů 0.
    pub size: u64,
    /// Čas poslední změny jako unixový čas UTC (sekundy).
    pub mtime: i64,
    /// Druh položky (soubor/adresář/odkaz).
    pub kind: VfsItemKind,
    /// Skrytá položka (název začíná tečkou na unixových systémech).
    pub hidden: bool,
    /// Položka jen pro čtení.
    pub readonly: bool,
    /// Šifrování položky archivu (čtení šifrované položky vyžaduje heslo).
    pub encryption: ItemEncryption,
    /// Symbolický odkaz, jehož cílem je adresář (jen u `kind == Link`).
    /// Druh zůstává Link, takže operace (kopie, přesun, mazání) dál pracují
    /// s odkazem samotným; příznak slouží jen výpisu a navigaci v UI
    /// a vyplňuje ho pouze `list_for_panel`.
    pub link_to_dir: bool,
}

impl VfsItem {
    /// Příznaky položky jako bitová maska (pro FFI i pro řazení v UI).
    pub fn flags(&self) -> u32 {
        let mut flags = 0u32;
        // Odkaz na adresář nese oba příznaky (DIR i LINK): v panelu se řadí
        // mezi adresáře a Enter do něj vstoupí.
        if self.kind == VfsItemKind::Dir || self.link_to_dir {
            flags |= ITEM_FLAG_DIR;
        }
        if self.kind == VfsItemKind::Link {
            flags |= ITEM_FLAG_LINK;
        }
        if self.hidden {
            flags |= ITEM_FLAG_HIDDEN;
        }
        if self.readonly {
            flags |= ITEM_FLAG_READONLY;
        }
        flags | self.encryption.flags()
    }
}

/// Stream pro čtení obsahu souboru z libovolného VFS.
pub trait VfsReadStream: Read + Send {}
/// Prázdný stream (položka archivu bez dat).
impl VfsReadStream for std::io::Empty {}
/// Stream pro zápis obsahu souboru do libovolného VFS.
pub trait VfsWriteStream: Write + Send {
    /// Dokončí zápis a potvrdí, že cíl data přijal (u FTP závěrečná odpověď
    /// serveru, u SFTP zavření souboru). Volá se po zapsání celého obsahu;
    /// stream zahozený bez `finish` (chyba, zrušení) se jen uzavře.
    fn finish(&mut self) -> std::io::Result<()> {
        self.flush()
    }
}

/// Společné rozhraní všech souborových systémů.
///
/// Cesty používají vždy lomítka `/` jako oddělovač a absolutní tvar
/// od kořene daného VFS (`/`, `/sub/adresar/soubor.txt`).
/// Jeden VFS používá UI z více vláken zároveň (výpis panelu na pozadí během
/// běžící operace), proto vyžadujeme `Send + Sync`; implementace si přístup
/// ke sdílenému stavu (spojení, heslo, dekompresní kurzor) zamykají samy.
pub trait Vfs: Send + Sync {
    /// Druh souborového systému.
    fn kind(&self) -> VfsKind;

    /// Krátký popis pro titulek panelu (např. cesta archivu nebo "FTP: host").
    fn label(&self) -> String;

    /// Vrátí výpis adresáře (bez `.` a `..`), nesetříděný – řazení dělá UI.
    fn list(&self, path: &str) -> SalResult<Vec<VfsItem>>;

    /// Výpis adresáře pro panel: jako `list`, navíc u odkazů doplní
    /// `link_to_dir`, umí-li to VFS levně zjistit. Rekurzivní průchody
    /// (hledání, kopírování, balení) volají `list`, aby cíle odkazů
    /// zbytečně nezjišťovaly.
    fn list_for_panel(&self, path: &str) -> SalResult<Vec<VfsItem>> {
        self.list(path)
    }

    /// Otevře soubor pro čtení (streamování).
    fn open_read(&self, path: &str) -> SalResult<Box<dyn VfsReadStream>>;

    /// Otevře soubor pro zápis; `size_hint` může pomoci vzdáleným protokolům.
    /// Selže, pokud cíl existuje (konflikt řeší volající).
    fn open_write(&self, path: &str, size_hint: Option<u64>) -> SalResult<Box<dyn VfsWriteStream>>;

    /// Vytvoří adresář (nevnořený; rodič už musí existovat).
    fn mkdir(&self, path: &str) -> SalResult<()>;

    /// Smaže soubor nebo (při `recursive`) neprázdný adresář.
    fn delete(&self, path: &str, recursive: bool) -> SalResult<()>;

    /// Smaže položku, jejíž druh volající už zná (z výpisu rodiče). Výchozí
    /// implementace volá `delete`; vzdálené VFS ji přepisují, aby se kvůli
    /// druhu položky znovu neptaly serveru.
    fn delete_known(&self, path: &str, _is_dir: bool, recursive: bool) -> SalResult<()> {
        self.delete(path, recursive)
    }

    /// Přejmenuje položku `path` na `new_name` (jen jméno, bez cesty).
    /// Existující jinou položku téhož jména nenahradí – vrátí AlreadyExists.
    fn rename(&self, path: &str, new_name: &str) -> SalResult<()>;

    /// Existuje položka na dané cestě?
    fn exists(&self, path: &str) -> SalResult<bool>;

    /// Je položka adresářem?
    fn is_dir(&self, path: &str) -> SalResult<bool>;

    /// Volné místo na úložišti v bajtech; `None` pokud nelze zjistit
    /// (archivy, vzdálené systémy bez podpory QUOTA).
    fn free_space(&self, _path: &str) -> SalResult<Option<u64>> {
        Ok(None)
    }

    /// Podporuje tento VFS zápis? (Archivy jsou v první verzi jen pro čtení.)
    fn writable(&self) -> bool {
        true
    }

    /// Přímý přístup k lokální implementaci, pokud jím VFS je.
    /// Slouží k optimalizaci přesunu v rámci jednoho disku (rename).
    fn as_local(&self) -> Option<&crate::local::LocalFs> {
        None
    }

    /// Cíl symbolického odkazu `path` (text, jak je v odkazu uložen).
    /// `None` = položka není odkaz, nebo VFS cíle odkazů číst neumí.
    fn read_link(&self, _path: &str) -> SalResult<Option<String>> {
        Ok(None)
    }

    /// Umí VFS vytvářet symbolické odkazy (`create_symlink`)?
    fn supports_symlinks(&self) -> bool {
        false
    }

    /// Vytvoří symbolický odkaz `path` ukazující na `target`.
    fn create_symlink(&self, _path: &str, _target: &str) -> SalResult<()> {
        Err(SalError::Io(crate::i18n::tr("Souborový systém nepodporuje symbolické odkazy.")))
    }

    /// Údaje o jedné položce zjištěné bez výpisu nadřazeného adresáře.
    /// Slouží přenosu ze složky, kterou systém nedovolí vypsat, i když
    /// jednotlivou položku zpřístupní (Koš na macOS po přetažení souboru).
    /// `Ok(None)` = VFS to neumí; chybějící nebo nepřístupná položka je chyba.
    fn item(&self, _path: &str) -> SalResult<Option<VfsItem>> {
        Ok(None)
    }

    /// Identita adresáře `dir` napříč instancemi VFS nad stejným úložištěm
    /// (dva lokální VFS, dvě připojení k témuž serveru): stejný řetězec =
    /// tentýž adresář. Podle ní se odmítá přenos do zdrojového adresáře.
    /// `None` = VFS identitu neumí (archivy); porovnává se pak jen instance.
    fn dir_identity(&self, _dir: &str) -> Option<String> {
        None
    }

    /// Může jádro před přenosem rekurzivně projít zdroj a spočítat celkovou
    /// velikost? U vzdálených protokolů (FTP/SFTP) by dvojitý výpis zbytečně
    /// prodlužoval operaci – vracíme false a progress běží bez celku.
    fn supports_size_scan(&self) -> bool {
        true
    }

    /// Pořadí dat souboru ve zdroji (offset v archivu). Čte-li se víc souborů
    /// v tomto pořadí, stačí proudovému archivu (TAR.GZ) jeden průchod místo
    /// dekomprese od začátku pro každý soubor. `None` = na pořadí nezáleží.
    fn read_order(&self, _path: &str) -> Option<u64> {
        None
    }

    /// Nastaví heslo pro čtení šifrovaných položek (None = zapomenout).
    /// Vrací false, pokud VFS hesla nepodporuje.
    fn set_password(&self, _password: Option<&str>) -> bool {
        false
    }

    /// Obsahuje VFS šifrované položky (archiv s heslem)?
    fn has_encrypted(&self) -> bool {
        false
    }
}

/// Seřadí položky adresáře `dir` podle pořadí dat ve zdroji (`Vfs::read_order`):
/// solidní 7z/RAR a TAR.GZ pak dekódují jedním průchodem místo opakování od
/// začátku. Bez pořadí (disk, síť) zůstane pořadí beze změny (řazení je stabilní).
///
/// Parametry:
/// - `vfs` – zdrojový souborový systém,
/// - `dir` – adresář položek,
/// - `items` – řazené položky,
/// - `name_of` – jméno položky.
pub fn sort_by_read_order<T>(vfs: &dyn Vfs, dir: &str, items: &mut [T], name_of: impl Fn(&T) -> &str) {
    items.sort_by_cached_key(|item| vfs.read_order(&join_path(dir, name_of(item))));
}

/// Spojí adresář a jméno na cestu ve stylu VFS (vždy s lomítky).
pub fn join_path(dir: &str, name: &str) -> String {
    // Kořen nesmí dostat dvojité lomítko; prázdný adresář bereme jako kořen.
    if dir.is_empty() || dir == "/" {
        format!("/{}", name)
    } else {
        format!("{}/{}", dir, name)
    }
}

/// Sjednotí oddělovače na `/`, odstraní koncové lomítko (kromě kořene).
/// Používá se po naparsování cest z UI, které může pracovat s OS cestami.
pub fn normalize_vfs_path(path: &str) -> String {
    let mut normalized = path.replace('\\', "/");
    // Odstranění koncových lomítek (kořen "/" zůstane).
    while normalized.len() > 1 && normalized.ends_with('/') {
        normalized.pop();
    }
    if normalized.is_empty() {
        normalized.push('/');
    }
    normalized
}

/// Rozdělí cestu na (adresář, jméno). Kořen vrací ("/", "").
pub fn split_path(path: &str) -> (String, String) {
    let path = normalize_vfs_path(path);
    match path.rfind('/') {
        Some(0) => ("/".to_string(), path[1..].to_string()),
        Some(idx) => (path[..idx].to_string(), path[idx + 1..].to_string()),
        None => (String::new(), path),
    }
}

/// Nadřazený adresář cesty; kořen vrátí sám sebe.
pub fn parent_path(path: &str) -> String {
    let (dir, _) = split_path(path);
    if dir.is_empty() {
        "/".to_string()
    } else {
        dir
    }
}

/// Převede cestu VFS na absolutní cestu na vzdáleném serveru (FTP/SFTP),
/// kde kořen VFS odpovídá domovskému adresáři `home` (bez koncového lomítka;
/// domov v kořeni serveru je tedy prázdný řetězec).
pub fn remote_path(home: &str, vfs_path: &str) -> String {
    let path = normalize_vfs_path(vfs_path);
    if path != "/" {
        format!("{}{}", home, path)
    } else if home.is_empty() {
        // Kořen serveru (typicky chroot): prázdnou cestu servery odmítají.
        "/".to_string()
    } else {
        home.to_string()
    }
}

/// Převede občanské datum a čas v UTC na unixové sekundy. Používá algoritmus
/// „days from civil“ (Howard Hinnant) bez závislosti na knihovně pro práci
/// s časem; měsíc 1–12, den 1–31.
pub fn civil_to_unix(year: i64, month: i64, day: i64, hour: i64, minute: i64, second: i64) -> i64 {
    // Leden a únor patří do předchozího „březnového“ roku (přestupný den je
    // pak na jeho konci).
    let y = if month <= 2 { year - 1 } else { year };
    let era = if y >= 0 { y } else { y - 399 } / 400;
    let yoe = y - era * 400;
    let mp = (month + 9) % 12;
    let doy = (153 * mp + 2) / 5 + day - 1;
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    let days = era * 146097 + doe - 719468;
    days * 86400 + hour * 3600 + minute * 60 + second
}

/// Převede SystemTime na unixové sekundy (čas před rokem 1970 / neznámý = 0).
pub fn system_time_to_unix(time: std::time::SystemTime) -> i64 {
    time.duration_since(std::time::UNIX_EPOCH)
        .map(|duration| duration.as_secs() as i64)
        .unwrap_or(0)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_join_and_normalize() {
        assert_eq!(join_path("/", "a"), "/a");
        assert_eq!(join_path("", "a"), "/a");
        assert_eq!(join_path("/x", "a"), "/x/a");
        assert_eq!(normalize_vfs_path("/x/"), "/x");
        assert_eq!(normalize_vfs_path("/x//"), "/x");
        assert_eq!(normalize_vfs_path("x\\y"), "x/y");
    }

    #[test]
    fn test_split_and_parent() {
        assert_eq!(
            split_path("/a/b/c.txt"),
            ("/a/b".to_string(), "c.txt".to_string())
        );
        assert_eq!(split_path("/c.txt"), ("/".to_string(), "c.txt".to_string()));
        assert_eq!(split_path("/"), ("/".to_string(), String::new()));
        assert_eq!(parent_path("/a/b"), "/a");
        assert_eq!(parent_path("/"), "/");
    }

    #[test]
    fn test_remote_path() {
        assert_eq!(remote_path("/home/user", "/"), "/home/user");
        assert_eq!(remote_path("/home/user", "/data/x.txt"), "/home/user/data/x.txt");
        // Domov v kořeni serveru (home je po oříznutí lomítka prázdný).
        assert_eq!(remote_path("", "/data"), "/data");
        assert_eq!(remote_path("", "/"), "/");
    }

    #[test]
    fn test_civil_to_unix() {
        assert_eq!(civil_to_unix(1970, 1, 1, 0, 0, 0), 0);
        assert_eq!(civil_to_unix(2024, 1, 2, 3, 4, 5), 1_704_164_645);
        // Přestupný den a den po něm.
        assert_eq!(civil_to_unix(2024, 3, 1, 0, 0, 0) - civil_to_unix(2024, 2, 29, 0, 0, 0), 86400);
        assert_eq!(civil_to_unix(1969, 12, 31, 23, 59, 59), -1);
    }
}
