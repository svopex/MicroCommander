// SPDX-FileCopyrightText: 2026 Open Samandarin Authors
// SPDX-License-Identifier: GPL-2.0-or-later

//! Samostatný soubor gzip (`.gz` bez TAR uvnitř) jako virtuální souborový
//! systém s jedinou položkou – rozbaleným souborem (jen pro čtení).
//!
//! Jméno položky je z hlavičky gzip (pole FNAME), jinak jméno archivu bez
//! přípony `.gz`. Velikost je z patičky (ISIZE, rozbalená velikost modulo
//! 4 GiB – u větších souborů jen přibližná; kopie čte data až do konce,
//! takže se nic neutrhne). Gzip soubor, který obsahuje TAR, otevírá `tarfs`.

use std::fs::File;
use std::io::{BufReader, Read, Seek, SeekFrom};
use std::path::{Path, PathBuf};

use flate2::read::{GzDecoder, MultiGzDecoder};

use crate::archive::{self, canonical_entry_name};
use crate::error::{SalError, SalResult};
use crate::vfs::{
    join_path, normalize_vfs_path, system_time_to_unix, ItemEncryption, Vfs, VfsItem, VfsItemKind, VfsKind, VfsReadStream,
    VfsWriteStream,
};

/// Magické bajty na začátku souboru gzip.
pub(crate) const GZIP_MAGIC: [u8; 2] = [0x1f, 0x8b];

/// Velikost bufferu čtení komprimovaných dat.
const READ_BUFFER_SIZE: usize = 256 * 1024;

/// Stream rozbaleného obsahu (gzip může mít víc členů za sebou).
impl VfsReadStream for MultiGzDecoder<BufReader<File>> {}

/// Jméno rozbaleného souboru podle jména archivu: bez přípony `.gz`
/// (`.tgz` už otevírá tarfs), jiné jméno dostane příponu `.out`.
fn name_from_archive(archive_path: &Path) -> String {
    let file_name = archive::archive_label(archive_path);
    let lower = file_name.to_lowercase();
    match lower.strip_suffix(".gz") {
        Some(stem) if !stem.is_empty() => file_name[..stem.len()].to_string(),
        _ => format!("{}.out", file_name),
    }
}

/// VFS nad samostatným souborem gzip.
pub struct GzipFs {
    archive_path: PathBuf,
    /// Jméno jediné položky (rozbaleného souboru).
    name: String,
    /// Rozbalená velikost podle patičky (modulo 4 GiB).
    size: u64,
    mtime: i64,
}

impl GzipFs {
    /// Otevře soubor gzip a přečte jméno, čas a velikost rozbaleného souboru.
    /// Soubor, který není platný gzip, vrací chybu s popisem.
    pub fn open(archive_path: &Path) -> SalResult<GzipFs> {
        let mut file = File::open(archive_path)?;
        let metadata = file.metadata()?;
        // Patička: posledních 4 bajtů je rozbalená velikost (little endian).
        let mut size_bytes = [0u8; 4];
        let size = if metadata.len() >= 18 {
            file.seek(SeekFrom::End(-4))?;
            file.read_exact(&mut size_bytes)?;
            u64::from(u32::from_le_bytes(size_bytes))
        } else {
            0
        };
        // Hlavička (jméno, čas) se načte s prvním rozbaleným bajtem; poškozený
        // gzip tu skončí chybou.
        file.seek(SeekFrom::Start(0))?;
        let mut decoder = GzDecoder::new(BufReader::new(file));
        decoder.read(&mut [0u8; 1]).map_err(|error| {
            SalError::Io(crate::i18n::trf("Soubor gzip nejde přečíst ({}).", &[&error]))
        })?;
        let header = decoder.header();
        // Jméno z hlavičky bez cesty, jinak podle jména archivu.
        let name = header
            .and_then(|header| header.filename())
            .map(|raw| canonical_entry_name(&String::from_utf8_lossy(raw)))
            .map(|name| name.rsplit('/').next().unwrap_or_default().to_string())
            .filter(|name| !name.is_empty())
            .unwrap_or_else(|| name_from_archive(archive_path));
        let header_mtime = header.map_or(0, |header| header.mtime());
        let mtime = if header_mtime > 0 {
            i64::from(header_mtime)
        } else {
            metadata.modified().map(system_time_to_unix).unwrap_or(0)
        };
        Ok(GzipFs { archive_path: archive_path.to_path_buf(), name, size, mtime })
    }

    /// Je cesta jediná položka archivu?
    fn is_entry(&self, path: &str) -> bool {
        normalize_vfs_path(path) == join_path("/", &self.name)
    }
}

/// Je cesta kořen archivu (jediný adresář)?
fn is_root(path: &str) -> bool {
    normalize_vfs_path(path) == "/"
}

impl Vfs for GzipFs {
    fn kind(&self) -> VfsKind {
        VfsKind::Gzip
    }

    fn label(&self) -> String {
        archive::archive_label(&self.archive_path)
    }

    fn list(&self, path: &str) -> SalResult<Vec<VfsItem>> {
        // Jediný adresář je kořen s jedinou položkou.
        if !is_root(path) {
            return Err(SalError::NotFound);
        }
        Ok(vec![VfsItem {
            name: self.name.clone(),
            size: self.size,
            mtime: self.mtime,
            kind: VfsItemKind::File,
            hidden: self.name.starts_with('.'),
            readonly: true,
            encryption: ItemEncryption::None,
            link_to_dir: false,
        }])
    }

    fn open_read(&self, path: &str) -> SalResult<Box<dyn VfsReadStream>> {
        if !self.is_entry(path) {
            return Err(SalError::NotFound);
        }
        let file = File::open(&self.archive_path)?;
        Ok(Box::new(MultiGzDecoder::new(BufReader::with_capacity(READ_BUFFER_SIZE, file))))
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
        Ok(is_root(path) || self.is_entry(path))
    }

    fn is_dir(&self, path: &str) -> SalResult<bool> {
        Ok(is_root(path))
    }

    fn writable(&self) -> bool {
        false
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use flate2::write::GzEncoder;
    use flate2::{Compression, GzBuilder};
    use std::fs;
    use std::io::Write;

    #[test]
    fn test_gzip_single_file() {
        let base = std::env::temp_dir().join(format!("salcore-gz-{}", std::process::id()));
        let _ = fs::remove_dir_all(&base);
        fs::create_dir_all(&base).unwrap();
        // Bez jména v hlavičce: položka se jmenuje podle archivu bez .gz.
        let plain = base.join("zprava.txt.gz");
        let mut encoder = GzEncoder::new(fs::File::create(&plain).unwrap(), Compression::default());
        encoder.write_all(b"obsah zpravy").unwrap();
        encoder.finish().unwrap();
        assert_eq!(archive::probe_archive(&plain), Some(VfsKind::Gzip));
        // Gzip šifrování nemá: prázdný souhrn s druhem archivu.
        let probe = archive::probe_encryption(&plain).1.unwrap();
        assert_eq!(probe.summary, archive::EncryptionSummary { kind: VfsKind::Gzip.as_i32() as u32, ..Default::default() });
        let vfs = GzipFs::open(&plain).unwrap();
        let items = vfs.list("/").unwrap();
        assert_eq!((items[0].name.as_str(), items[0].size), ("zprava.txt", 12));
        let mut text = String::new();
        vfs.open_read("/zprava.txt").unwrap().read_to_string(&mut text).unwrap();
        assert_eq!(text, "obsah zpravy");
        assert!(vfs.open_read("/jine.txt").is_err());

        // Jméno z hlavičky gzip má přednost.
        let named = base.join("data.gz");
        let mut encoder = GzBuilder::new().filename("puvodni.log").write(fs::File::create(&named).unwrap(), Compression::default());
        encoder.write_all(b"x").unwrap();
        encoder.finish().unwrap();
        assert_eq!(GzipFs::open(&named).unwrap().list("/").unwrap()[0].name, "puvodni.log");

        // Soubor, který není gzip, nejde otevřít.
        fs::write(base.join("spatny.gz"), b"\x1f\x8bnesmysl").unwrap();
        assert!(GzipFs::open(&base.join("spatny.gz")).is_err());
        fs::remove_dir_all(&base).unwrap();
    }
}
