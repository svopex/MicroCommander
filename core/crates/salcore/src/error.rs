// SPDX-FileCopyrightText: 2026 Open Samandarin Authors
// SPDX-License-Identifier: GPL-2.0-or-later

//! Jednotné chyby jádra MicroCommanderu.
//!
//! Jádro vrací `SalError` ze všech operací; FFI vrstva je převádí na
//! numerické kódy a texty, UI podle nich rozhoduje (např. zda se zeptat
//! na přepsání existujícího souboru).

use std::fmt;
use std::io;

/// Chyba operace jádra. Přes FFI se předává jako číselný kód (viz `code`):
/// kladná hodnota 1 znamená zrušení uživatelem, záporné hodnoty jsou chyby.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum SalError {
    /// Operaci zrušil uživatel (není to selhání).
    Cancelled,
    /// Cesta nebo soubor neexistuje.
    NotFound,
    /// Cílový soubor/adresář už existuje.
    AlreadyExists,
    /// Adresář není prázdný (např. při mazání bez rekurze).
    NotEmpty,
    /// Přístup odepřen / nedostatečná práva.
    PermissionDenied,
    /// Šifrovaná položka archivu – je potřeba zadat heslo.
    PasswordRequired,
    /// Zadané heslo k archivu je chybné.
    InvalidPassword,
    /// Obecná vstupně-výstupní nebo síťová chyba.
    Io(String),
}

/// Numerické kódy chyb pro FFI (musí odpovídat konstantám v microcommander.h).
pub const SAL_ERR_CANCELLED: i32 = 1;
/// Úspěch (nula) – používá FFI vrstva.
pub const SAL_OK: i32 = 0;
pub const SAL_ERR_GENERIC: i32 = -1;
pub const SAL_ERR_NOT_FOUND: i32 = -2;
pub const SAL_ERR_EXISTS: i32 = -3;
pub const SAL_ERR_NOT_EMPTY: i32 = -4;
pub const SAL_ERR_PERMISSION: i32 = -5;
// Kód -6 se nepoužívá (dřívější chyba vytvoření adresáře); čísla ostatních
// kódů se kvůli tomu neposouvají.
pub const SAL_ERR_PASSWORD_REQUIRED: i32 = -7;
pub const SAL_ERR_BAD_PASSWORD: i32 = -8;

impl SalError {
    /// Převede chybu na číselný kód pro FFI vrstvu.
    pub fn code(&self) -> i32 {
        match self {
            SalError::Cancelled => SAL_ERR_CANCELLED,
            SalError::NotFound => SAL_ERR_NOT_FOUND,
            SalError::AlreadyExists => SAL_ERR_EXISTS,
            SalError::NotEmpty => SAL_ERR_NOT_EMPTY,
            SalError::PermissionDenied => SAL_ERR_PERMISSION,
            SalError::PasswordRequired => SAL_ERR_PASSWORD_REQUIRED,
            SalError::InvalidPassword => SAL_ERR_BAD_PASSWORD,
            SalError::Io(_) => SAL_ERR_GENERIC,
        }
    }
}

impl fmt::Display for SalError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        // Pevné texty se překládají do jazyka jádra, text Io už je hotová hláška
        match self {
            SalError::Cancelled => f.write_str(&crate::i18n::tr("Operace byla zrušena.")),
            SalError::NotFound => f.write_str(&crate::i18n::tr("Soubor nebo adresář nebyl nalezen.")),
            SalError::AlreadyExists => f.write_str(&crate::i18n::tr("Cíl už existuje.")),
            SalError::NotEmpty => f.write_str(&crate::i18n::tr("Adresář není prázdný.")),
            SalError::PermissionDenied => f.write_str(&crate::i18n::tr("Přístup odepřen.")),
            SalError::PasswordRequired => f.write_str(&crate::i18n::tr("Soubor v archivu je zaheslovaný – zadejte heslo.")),
            SalError::InvalidPassword => f.write_str(&crate::i18n::tr("Chybné heslo k archivu.")),
            SalError::Io(msg) => write!(f, "{}", msg),
        }
    }
}

impl std::error::Error for SalError {}

impl From<io::Error> for SalError {
    /// Mapuje systémové IO chyby na sémantické kódy jádra,
    /// aby UI mohlo reagovat podle druhu chyby.
    fn from(err: io::Error) -> Self {
        // Chyba jádra zabalená do io::Error (čtecí streamy archivů hlásí přes
        // Read např. chybné heslo) se vybalí beze změny, aby UI dostalo její kód.
        if let Some(inner) = err.get_ref().and_then(|inner| inner.downcast_ref::<SalError>()) {
            return inner.clone();
        }
        match err.kind() {
            io::ErrorKind::NotFound => SalError::NotFound,
            io::ErrorKind::AlreadyExists => SalError::AlreadyExists,
            io::ErrorKind::PermissionDenied => SalError::PermissionDenied,
            io::ErrorKind::DirectoryNotEmpty => SalError::NotEmpty,
            _ => SalError::Io(err.to_string()),
        }
    }
}

pub type SalResult<T> = Result<T, SalError>;
