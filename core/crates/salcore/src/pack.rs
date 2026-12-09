// SPDX-FileCopyrightText: 2026 Open Samandarin Authors
// SPDX-License-Identifier: GPL-2.0-or-later

//! Vytváření archivů ZIP a 7z z položek libovolného VFS.
//!
//! Čtení archivů řeší archivní VFS (`zipfs`, `sevenzfs`…); tady je opačný
//! směr – „zabal“ vybrané položky do nového archivu na lokálním disku
//! (obdoba Salamander Pack). Nejdřív se projde celý strom vybraných položek
//! (`collect_entries`), pak se soubory streamovaně zapíšou.
//!
//! ZIP: komprese Deflate, šifrování souborů AES-256 (WinZip AE-2, doporučeno)
//! nebo ZipCrypto (slabé, jen kvůli kompatibilitě se starými programy).
//! Adresářové položky se nešifrují (nenesou data).
//!
//! 7z: komprese LZMA2 po solidních blocích, šifrování AES-256 obsahu
//! a volitelně i hlaviček (jména souborů bez hesla nejsou vidět).

use std::cell::RefCell;
use std::collections::HashMap;
use std::io::{self, BufReader, BufWriter, Read, Write};
use std::path::Path;

use sevenz_rust2::encoder_options::{AesEncoderOptions, Lzma2Options};
use sevenz_rust2::{ArchiveEntry, ArchiveWriter, EncoderConfiguration, NtTime, Password, SourceReader};
use zip::unstable::write::FileOptionsExt;
use zip::write::{FileOptions, SimpleFileOptions};
use zip::{AesMode, ZipWriter};

use crate::error::{SalError, SalResult};
use crate::ops::{ProgressCallback, TransferStats};
use crate::vfs::{join_path, sort_by_read_order, Vfs, VfsItem, VfsItemKind, VfsReadStream};

/// Velikost přenosového bufferu při balení.
const PACK_BUFFER_SIZE: usize = 256 * 1024;

/// Velikost bufferu výstupního souboru 7z.
const OUTPUT_BUFFER_SIZE: usize = 1024 * 1024;
/// Nejvyšší součet velikostí souborů jednoho solidního bloku 7z. Větší blok
/// zlepší kompresi jen nepatrně, ale zpomalí otevření jednoho souboru
/// z archivu (dekóduje se blok od začátku).
const SOLID_BLOCK_LIMIT: u64 = 64 * 1024 * 1024;
/// Úroveň komprese LZMA2 (5 = „Normální“ jako výchozí v 7-Zipu).
const LZMA2_LEVEL: u32 = 5;
/// Velikost kusu dat, který komprimuje jedno vlákno LZMA2 (= slovník úrovně 5).
const LZMA2_CHUNK_SIZE: u64 = 16 * 1024 * 1024;
/// Nejvíc vláken komprese LZMA2 (víc paměti než užitku nad tuto mez; velký
/// soubor nad limit bloku tvoří blok sám a využije je všechna).
const LZMA2_MAX_THREADS: u32 = 8;
/// Síla odvození klíče AES v 7z (2^19 iterací SHA-256 jako 7-Zip; výchozí
/// hodnota knihovny 2^8 by usnadnila hádání hesla).
const SEVEN_ZIP_KDF_CYCLES_POWER: u8 = 19;

/// Šifrování souborů v nově vytvářeném ZIP archivu.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum PackEncryption {
    /// Bez hesla.
    None,
    /// AES-256 (WinZip AE-2) – bezpečné, podporuje 7-Zip, WinZip, Salamander, macOS Archive Utility ne.
    Aes256(String),
    /// Tradiční ZipCrypto – slabé, ale čitelné prakticky všemi programy.
    ZipCrypto(String),
}

/// Položka k zabalení zjištěná průchodem zdroje.
struct PackEntry {
    /// Cesta ve zdrojovém VFS.
    src_path: String,
    /// Jméno uvnitř archivu (`dir/soubor.txt`).
    entry_name: String,
    is_dir: bool,
    /// Velikost z výpisu (pro průběh a rozdělení do bloků 7z).
    size: u64,
    /// Čas změny z výpisu (unixový čas; 0 = neznámý).
    mtime: i64,
}

/// Druh položky z výpisu: Some(true/false) u adresáře/souboru, None u
/// odkazu (cíl se ověří dotazem).
fn known_dir(kind: VfsItemKind) -> Option<bool> {
    match kind {
        VfsItemKind::Dir => Some(true),
        VfsItemKind::File => Some(false),
        VfsItemKind::Link => None,
    }
}

/// Projde vybrané položky adresáře `src_dir` (adresáře rekurzivně) a vrátí
/// seznam položek k zabalení. Vybrané položky leží v kořeni archivu; jméno,
/// které ve výpisu není, se ověří přímým dotazem. Položky jdou v pořadí dat
/// zdroje (`sort_by_read_order`) – balení ze solidního archivu ho čte jedním průchodem.
fn collect_entries(src: &dyn Vfs, src_dir: &str, names: &[&str]) -> SalResult<Vec<PackEntry>> {
    let listing = src.list(src_dir).unwrap_or_default();
    let by_name: HashMap<&str, &VfsItem> = listing.iter().map(|item| (item.name.as_str(), item)).collect();
    let mut selected: Vec<&str> = names.to_vec();
    sort_by_read_order(src, src_dir, &mut selected, |name| name);
    let mut entries = Vec::new();
    for name in selected {
        collect_item(src, src_dir, name, by_name.get(name).copied(), "", &mut entries)?;
    }
    Ok(entries)
}

/// Přidá do `entries` jednu položku (adresář i s obsahem rekurzivně).
///
/// Parametry:
/// - `parent_dir` – adresář položky ve zdrojovém VFS,
/// - `name` – jméno položky,
/// - `item` – položka z výpisu rodiče (druh, velikost, čas; None = neznámá),
/// - `entry_prefix` – cesta nadřazeného adresáře uvnitř archivu („“ nebo „dir/“).
fn collect_item(
    src: &dyn Vfs,
    parent_dir: &str,
    name: &str,
    item: Option<&VfsItem>,
    entry_prefix: &str,
    entries: &mut Vec<PackEntry>,
) -> SalResult<()> {
    let src_path = join_path(parent_dir, name);
    let entry_name = format!("{}{}", entry_prefix, name);
    // Druh z výpisu; odkaz a neznámá položka se ověří dotazem.
    let is_dir = match item.and_then(|item| known_dir(item.kind)) {
        Some(value) => value,
        None => src.is_dir(&src_path)?,
    };
    entries.push(PackEntry {
        src_path: src_path.clone(),
        entry_name: entry_name.clone(),
        is_dir,
        size: if is_dir { 0 } else { item.map_or(0, |item| item.size) },
        mtime: item.map_or(0, |item| item.mtime),
    });
    if is_dir {
        let child_prefix = format!("{}/", entry_name);
        let mut children = src.list(&src_path)?;
        sort_by_read_order(src, &src_path, &mut children, |child| &child.name);
        for child in &children {
            collect_item(src, &src_path, &child.name, Some(child), &child_prefix, entries)?;
        }
    }
    Ok(())
}

/// Celková velikost souborů pro procentuální průběh (jen pokud VFS umí
/// velikosti spolehlivě zjistit, jinak 0 = neznámý celek).
fn total_size(src: &dyn Vfs, entries: &[PackEntry]) -> u64 {
    if src.supports_size_scan() {
        entries.iter().filter(|entry| !entry.is_dir).map(|entry| entry.size).sum()
    } else {
        0
    }
}

/// Statistika zabalených položek (počty souborů, adresářů a bajtů).
fn pack_stats(entries: &[PackEntry], bytes: u64) -> TransferStats {
    let dirs = entries.iter().filter(|entry| entry.is_dir).count() as u64;
    TransferStats { files: entries.len() as u64 - dirs, dirs, bytes, skipped: 0 }
}

/// Zabalí vybrané položky z `src_dir` do nového ZIP archivu se zvoleným
/// šifrováním. Existující cílový soubor se přepíše, adresáře se zabalí
/// včetně obsahu. Prázdné heslo u AES/ZipCrypto je chyba (archiv by byl
/// nečitelný).
pub fn pack_zip(
    src: &dyn Vfs,
    src_dir: &str,
    names: &[&str],
    dest: &Path,
    encryption: &PackEncryption,
    progress: &mut dyn ProgressCallback,
) -> SalResult<TransferStats> {
    // Kontrola hesla před vytvořením cílového souboru.
    match encryption {
        PackEncryption::Aes256(password) | PackEncryption::ZipCrypto(password) if password.is_empty() => {
            return Err(empty_password_error());
        }
        _ => {}
    }

    let entries = collect_entries(src, src_dir, names)?;
    let total_bytes = total_size(src, &entries);
    if !progress.on_progress(0, total_bytes) {
        return Err(SalError::Cancelled);
    }

    let file = std::fs::File::create(dest)?;
    let mut writer = ZipWriter::new(file);
    let base: SimpleFileOptions = SimpleFileOptions::default()
        .compression_method(zip::CompressionMethod::Deflated);
    // Volby pro soubory podle šifrování (heslo si volby jen půjčují).
    let options: FileOptions<'_, ()> = match encryption {
        PackEncryption::None => base,
        PackEncryption::Aes256(password) => base.with_aes_encryption(AesMode::Aes256, password),
        PackEncryption::ZipCrypto(password) => base.with_deprecated_encryption(password.as_bytes()),
    };

    let mut buffer = vec![0u8; PACK_BUFFER_SIZE];
    let mut transferred = 0u64;
    for entry in &entries {
        // Adresáře jako adresářové položky bez šifrování (nenesou data).
        if entry.is_dir {
            writer.add_directory(entry.entry_name.as_str(), base)?;
            continue;
        }
        // Soubor streamovaně po blocích s hlášením průběhu (false = zrušit).
        let mut reader = src.open_read(&entry.src_path)?;
        writer.start_file(entry.entry_name.as_str(), options)?;
        loop {
            let read = reader.read(&mut buffer)?;
            if read == 0 {
                break;
            }
            writer.write_all(&buffer[..read])?;
            transferred += read as u64;
            if !progress.on_progress(transferred, total_bytes) {
                return Err(SalError::Cancelled);
            }
        }
    }

    writer.finish()?;
    progress.on_progress(total_bytes, total_bytes);
    Ok(pack_stats(&entries, transferred))
}

/// Chyba prázdného hesla u šifrovaného archivu.
fn empty_password_error() -> SalError {
    SalError::Io(crate::i18n::tr("Heslo pro šifrovaný archiv nesmí být prázdné."))
}

/// Převede chybu knihovny 7z při zápisu na chybu jádra; chyba čtení zdroje
/// (zrušení, heslo…) projde v io::Error beze změny (viz `LazySourceReader`).
fn seven_zip_write_error(error: sevenz_rust2::Error) -> SalError {
    let detail = error.to_string();
    crate::sevenzfs::file_error(error).unwrap_or_else(|| SalError::Io(crate::i18n::trf("Archiv 7z nejde vytvořit ({}).", &[&detail])))
}

/// Průběh balení 7z sdílený čtecími adaptéry souborů.
struct SevenZipProgress<'a> {
    progress: &'a mut dyn ProgressCallback,
    total_bytes: u64,
    transferred: u64,
    /// Kolik bajtů bylo naposledy nahlášeno (průběh se hlásí po větších krocích).
    reported: u64,
}

/// Stav zdrojového souboru čteného pro blok 7z.
enum SourceState {
    /// Ještě se nečetlo.
    Pending,
    /// Otevřený stream s bufferem (knihovna čte po 4 KiB).
    Open(BufReader<Box<dyn VfsReadStream>>),
    /// Dočteno a zavřeno.
    Done,
}

/// Čtení souboru zdroje pro blok 7z: stream se otevře až při prvním čtení
/// a po dočtení zavře, takže u bloku s tisíci soubory je otevřený vždy jen
/// jeden (knihovna dostane čtenáře všech souborů bloku najednou). Chyba
/// zdroje se vrací jako io::Error s původní chybou jádra uvnitř (vybalí ji
/// `SalError::from`, takže volající dostane např. kód hesla).
struct LazySourceReader<'a, 'p> {
    src: &'a dyn Vfs,
    path: &'a str,
    state: SourceState,
    progress: &'a RefCell<SevenZipProgress<'p>>,
}

impl Read for LazySourceReader<'_, '_> {
    fn read(&mut self, buf: &mut [u8]) -> io::Result<usize> {
        if let SourceState::Pending = self.state {
            let stream = self.src.open_read(self.path).map_err(io::Error::other)?;
            self.state = SourceState::Open(BufReader::with_capacity(PACK_BUFFER_SIZE, stream));
        }
        let SourceState::Open(stream) = &mut self.state else {
            return Ok(0);
        };
        let read = stream.read(buf)?;
        // Dočtený soubor se hned zavře (uvolní spojení či soubor).
        if read == 0 {
            self.state = SourceState::Done;
            return Ok(0);
        }
        // Průběh po krocích velikosti bufferu; false = uživatel operaci zrušil.
        let mut progress = self.progress.borrow_mut();
        progress.transferred += read as u64;
        if progress.transferred - progress.reported >= PACK_BUFFER_SIZE as u64 {
            progress.reported = progress.transferred;
            let (done, total) = (progress.transferred, progress.total_bytes);
            if !progress.progress.on_progress(done, total) {
                return Err(io::Error::other(SalError::Cancelled));
            }
        }
        Ok(read)
    }
}

/// Atributy DOS/Windows v 7z: adresář, archivní soubor.
const WINDOWS_ATTRIBUTE_DIRECTORY: u32 = 0x10;
const WINDOWS_ATTRIBUTE_ARCHIVE: u32 = 0x20;
/// Příznak 7-Zipu „horních 16 bitů atributů je unixový `st_mode`“.
const WINDOWS_ATTRIBUTE_UNIX_EXTENSION: u32 = 0x8000;
/// Výchozí unixový mód adresáře a souboru, když zdroj práva nezná.
const DEFAULT_DIR_MODE: u32 = 0o040755;
const DEFAULT_FILE_MODE: u32 = 0o100644;

/// Unixový mód položky (typ + práva): u lokálního disku skutečný, jinak výchozí.
fn unix_mode(src: &dyn Vfs, entry: &PackEntry) -> u32 {
    use std::os::unix::fs::PermissionsExt;
    let default = if entry.is_dir { DEFAULT_DIR_MODE } else { DEFAULT_FILE_MODE };
    let Some(local) = src.as_local() else {
        return default;
    };
    // Typ podle zabalené položky (odkaz se balí jako to, na co ukazuje), práva z disku.
    let type_bits = default & 0o170000;
    std::fs::metadata(local.disk_path(&entry.src_path))
        .map(|metadata| type_bits | (metadata.permissions().mode() & 0o7777))
        .unwrap_or(default)
}

/// Položka archivu 7z pro zabalenou položku (jméno, druh, čas změny, atributy).
/// Atributy nesou i unixový mód jako u 7-Zipu na Unixu – bez nich by
/// libarchive (bsdtar, Archivní nástroj) rozbalil adresář bez práva vstupu.
fn seven_zip_entry(src: &dyn Vfs, entry: &PackEntry) -> ArchiveEntry {
    let mut archive_entry = if entry.is_dir {
        ArchiveEntry::new_directory(&entry.entry_name)
    } else {
        ArchiveEntry::new_file(&entry.entry_name)
    };
    if entry.mtime > 0 {
        archive_entry.has_last_modified_date = true;
        archive_entry.last_modified_date = NtTime::from(crate::sevenzfs::unix_to_nt_time(entry.mtime));
    }
    let dos = if entry.is_dir { WINDOWS_ATTRIBUTE_DIRECTORY } else { WINDOWS_ATTRIBUTE_ARCHIVE };
    archive_entry.has_windows_attributes = true;
    archive_entry.windows_attributes = dos | WINDOWS_ATTRIBUTE_UNIX_EXTENSION | (unix_mode(src, entry) << 16);
    archive_entry
}

/// Kompresní metody 7z: LZMA2 (vícevláknově), se šifrováním AES-256 před ní
/// (metoda nejblíž výstupu je v knihovně první – data se zkomprimují a pak zašifrují).
fn seven_zip_methods(password: Option<&str>) -> Vec<EncoderConfiguration> {
    let threads = std::thread::available_parallelism().map_or(1, |count| count.get() as u32).min(LZMA2_MAX_THREADS);
    let lzma2 = EncoderConfiguration::from(Lzma2Options::from_level_mt(LZMA2_LEVEL, threads, LZMA2_CHUNK_SIZE));
    match password {
        Some(password) => {
            let mut aes = AesEncoderOptions::new(Password::from(password));
            aes.num_cycles_power = SEVEN_ZIP_KDF_CYCLES_POWER;
            vec![EncoderConfiguration::from(aes), lzma2]
        }
        None => vec![lzma2],
    }
}

/// Zabalí vybrané položky z `src_dir` do nového 7z archivu.
///
/// Parametry:
/// - `src`, `src_dir`, `names` – zdrojové VFS, adresář a jména vybraných položek,
/// - `dest` – cílový archiv na lokálním disku (existující se přepíše),
/// - `password` – heslo pro šifrování AES-256 (None = bez šifrování; prázdné je chyba),
/// - `encrypt_names` – šifrovat i hlavičky (jména souborů); jen s heslem,
/// - `progress` – průběh a zrušení.
///
/// Soubory jdou do solidních bloků po nejvýš `SOLID_BLOCK_LIMIT` bajtech,
/// adresáře a prázdné soubory jako položky bez dat.
pub fn pack_7z(
    src: &dyn Vfs,
    src_dir: &str,
    names: &[&str],
    dest: &Path,
    password: Option<&str>,
    encrypt_names: bool,
    progress: &mut dyn ProgressCallback,
) -> SalResult<TransferStats> {
    if password.is_some_and(str::is_empty) {
        return Err(empty_password_error());
    }
    let entries = collect_entries(src, src_dir, names)?;
    let total_bytes = total_size(src, &entries);
    if !progress.on_progress(0, total_bytes) {
        return Err(SalError::Cancelled);
    }

    // Výstup přes buffer: šifrování AES v knihovně zapisuje po 16bajtových
    // blocích, bez bufferu by to byl jeden zápis do souboru na každý blok.
    let output = BufWriter::with_capacity(OUTPUT_BUFFER_SIZE, std::fs::File::create(dest)?);
    let mut writer = ArchiveWriter::new(output).map_err(seven_zip_write_error)?;
    writer.set_content_methods(seven_zip_methods(password));
    writer.set_encrypt_header(encrypt_names && password.is_some());
    let state = RefCell::new(SevenZipProgress { progress, total_bytes, transferred: 0, reported: 0 });

    // Adresáře a prázdné soubory nenesou data – položky bez bloku; soubory
    // s daty jdou po solidních blocích (pořadí průchodu, blok do limitu velikosti).
    let (files, dataless): (Vec<&PackEntry>, Vec<&PackEntry>) =
        entries.iter().partition(|entry| !entry.is_dir && entry.size > 0);
    for entry in dataless {
        let mut archive_entry = seven_zip_entry(src, entry);
        archive_entry.has_stream = false;
        writer.push_archive_entry::<&[u8]>(archive_entry, None).map_err(seven_zip_write_error)?;
    }
    let mut start = 0;
    while start < files.len() {
        let mut end = start;
        let mut block_size = 0u64;
        while end < files.len() && (end == start || block_size + files[end].size <= SOLID_BLOCK_LIMIT) {
            block_size += files[end].size;
            end += 1;
        }
        let block = &files[start..end];
        let archive_entries: Vec<ArchiveEntry> = block.iter().map(|entry| seven_zip_entry(src, entry)).collect();
        let readers: Vec<SourceReader<LazySourceReader<'_, '_>>> = block
            .iter()
            .map(|entry| {
                SourceReader::new(LazySourceReader { src, path: &entry.src_path, state: SourceState::Pending, progress: &state })
            })
            .collect();
        writer.push_archive_entries(archive_entries, readers).map_err(seven_zip_write_error)?;
        start = end;
    }

    let output = writer.finish()?;
    // Zbytek bufferu na disk; chyba zápisu (plný disk) se nesmí ztratit při zahození.
    output.into_inner().map_err(|error| SalError::from(error.into_error()))?;
    let state = state.into_inner();
    let transferred = state.transferred;
    state.progress.on_progress(total_bytes, total_bytes);
    Ok(pack_stats(&entries, transferred))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::local::LocalFs;
    use crate::ops::NoProgress;
    use crate::zipfs::ZipFs;
    use std::fs;

    /// Připraví zdrojový strom: a.txt a pod/b.txt v unikátním temp adresáři.
    fn prepare_source(tag: &str) -> std::path::PathBuf {
        let base = std::env::temp_dir().join(format!("salcore-pack-{}-{}", tag, std::process::id()));
        let _ = fs::remove_dir_all(&base);
        fs::create_dir_all(base.join("src/pod")).unwrap();
        fs::write(base.join("src/a.txt"), b"obsah a").unwrap();
        fs::write(base.join("src/pod/b.txt"), b"tajny obsah b").unwrap();
        base
    }

    /// Přečte celý soubor z VFS do řetězce.
    fn read_all(vfs: &dyn Vfs, path: &str) -> SalResult<String> {
        let mut reader = vfs.open_read(path)?;
        let mut text = String::new();
        reader.read_to_string(&mut text)?;
        Ok(text)
    }

    /// Zabalí a.txt + pod/ s daným šifrováním a vrátí cestu k archivu.
    fn pack_with(base: &std::path::Path, encryption: &PackEncryption) -> std::path::PathBuf {
        let src = LocalFs::new(None).unwrap();
        let dest = base.join("out.zip");
        let src_dir = base.join("src").to_string_lossy().to_string();
        let stats = pack_zip(&src, &src_dir, &["a.txt", "pod"], &dest, encryption, &mut NoProgress).unwrap();
        assert_eq!(stats.files, 2);
        assert_eq!(stats.bytes, 7 + 13);
        dest
    }

    #[test]
    fn test_pack_keeps_directory_structure() {
        let base = prepare_source("plain");
        let dest = pack_with(&base, &PackEncryption::None);
        let zip = ZipFs::open(&dest).unwrap();
        assert!(!zip.has_encrypted());
        // Vnořený soubor musí být v archivu pod svou cestou (pod/b.txt).
        assert_eq!(read_all(&zip, "/pod/b.txt").unwrap(), "tajny obsah b");
        fs::remove_dir_all(&base).unwrap();
    }

    #[test]
    fn test_pack_aes256_roundtrip() {
        let base = prepare_source("aes");
        let dest = pack_with(&base, &PackEncryption::Aes256("heslo123".to_string()));
        let zip = ZipFs::open(&dest).unwrap();
        assert!(zip.has_encrypted());

        // Výpis funguje bez hesla a hlásí šifrované položky.
        let items = zip.list("/pod").unwrap();
        assert_eq!(items[0].name, "b.txt");
        assert_eq!(items[0].encryption, crate::vfs::ItemEncryption::Aes256);
        assert_eq!(items[0].size, 13);

        // Bez hesla → PasswordRequired, chybné heslo → InvalidPassword, správné → obsah.
        assert_eq!(read_all(&zip, "/pod/b.txt").unwrap_err(), SalError::PasswordRequired);
        zip.set_password(Some("spatne"));
        assert_eq!(read_all(&zip, "/pod/b.txt").unwrap_err(), SalError::InvalidPassword);
        zip.set_password(Some("heslo123"));
        assert_eq!(read_all(&zip, "/pod/b.txt").unwrap(), "tajny obsah b");
        assert_eq!(read_all(&zip, "/a.txt").unwrap(), "obsah a");

        // Archiv je opravdu AES-256 (WinZip AE-x, kompresní metoda 99 v hlavičce).
        let raw = fs::read(&dest).unwrap();
        assert!(raw.windows(2).any(|w| w == [0x01, 0x99]), "chybí AES extra field 0x9901");
        fs::remove_dir_all(&base).unwrap();
    }

    #[test]
    fn test_pack_zipcrypto_roundtrip() {
        let base = prepare_source("zc");
        let dest = pack_with(&base, &PackEncryption::ZipCrypto("stare".to_string()));
        let zip = ZipFs::open(&dest).unwrap();
        assert!(zip.has_encrypted());
        assert_eq!(zip.list("/pod").unwrap()[0].encryption, crate::vfs::ItemEncryption::ZipCrypto);
        assert_eq!(read_all(&zip, "/a.txt").unwrap_err(), SalError::PasswordRequired);
        zip.set_password(Some("stare"));
        assert_eq!(read_all(&zip, "/a.txt").unwrap(), "obsah a");
        fs::remove_dir_all(&base).unwrap();
    }

    #[test]
    fn test_pack_rejects_empty_password() {
        let base = prepare_source("empty");
        let src = LocalFs::new(None).unwrap();
        let src_dir = base.join("src").to_string_lossy().to_string();
        let result = pack_zip(&src, &src_dir, &["a.txt"], &base.join("x.zip"),
                                        &PackEncryption::Aes256(String::new()), &mut NoProgress);
        assert!(result.is_err());
        assert!(!base.join("x.zip").exists());
        fs::remove_dir_all(&base).unwrap();
    }
}
