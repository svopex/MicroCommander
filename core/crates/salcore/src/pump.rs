// SPDX-FileCopyrightText: 2026 Open Samandarin Authors
// SPDX-License-Identifier: GPL-2.0-or-later

//! Převod „push“ dekodérů archivů na čtecí stream VFS.
//!
//! Knihovny pro 7z a RAR obsah položky samy zapisují (do `Write`, resp. volají
//! closure s `Read` jednu položku po druhé) – nejde je tedy číst po kouscích
//! z vlákna, které o data žádá. Dekodér proto běží ve vlastním vlákně a bloky
//! dat posílá omezeným kanálem; `ChannelReader` je na druhé straně vydává jako
//! obyčejný `Read`. Omezená hloubka kanálu drží spotřebu paměti nízko
//! (dekodér čeká, dokud čtenář nepřebere data).
//!
//! Vlákno dekodéru (`DecoderWorker`) žije přes víc čtených položek: čtení
//! v pořadí archivu tak u solidních archivů pokračuje tam, kde předchozí
//! položka skončila, místo dekódování od začátku.

use std::io::{self, Read, Write};
use std::sync::mpsc::{Receiver, Sender, SyncSender};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use crate::error::{SalError, SalResult};
use crate::vfs::VfsReadStream;

/// Velikost jednoho bloku dat posílaného kanálem.
pub(crate) const CHUNK_SIZE: usize = 256 * 1024;
/// Počet bloků, které smí čekat v kanálu (dekodér předbíhá čtenáře nejvýš o tolik).
pub(crate) const CHANNEL_DEPTH: usize = 4;

/// Jak dlouho čeká nečinné vlákno dekodéru na další požadavek, než skončí
/// (uvolní soubor a paměť dekodéru). Kopie čte soubory hned za sebou,
/// prodleva slouží jen k ukončení zapomenutého vlákna.
pub(crate) const WORKER_IDLE_TIMEOUT: Duration = Duration::from_secs(60);

/// Zpráva kanálu: blok dat, nebo chyba dekódování (pak už nic nepřijde).
/// Konec dat značí zavření kanálu (zahození odesílatele).
pub(crate) type Chunk = Result<Vec<u8>, SalError>;

/// Nový kanál pro jednu čtenou položku (odesílatel pro dekodér, příjemce pro stream).
pub(crate) fn chunk_channel() -> (SyncSender<Chunk>, Receiver<Chunk>) {
    std::sync::mpsc::sync_channel(CHANNEL_DEPTH)
}

/// `Write` adaptér pro dekodér, který obsah zapisuje: data sbírá do bloků
/// a posílá je kanálem. Zavřený kanál (čtenář stream zahodil) se hlásí
/// chybou `BrokenPipe`, aby dekodér zbytečně nepokračoval.
pub(crate) struct ChannelWriter {
    tx: SyncSender<Chunk>,
    buffer: Vec<u8>,
}

impl ChannelWriter {
    /// - Parameter tx: odesílací strana kanálu čtené položky
    pub(crate) fn new(tx: SyncSender<Chunk>) -> Self {
        ChannelWriter { tx, buffer: Vec::new() }
    }

    /// Pošle čtenáři chybu (po ní už žádná data nepřijdou).
    pub(crate) fn send_error(&self, error: SalError) {
        let _ = self.tx.send(Err(error));
    }

    /// Odešle nasbíraná data jako jeden blok.
    fn send_buffer(&mut self) -> io::Result<()> {
        if self.buffer.is_empty() {
            return Ok(());
        }
        // Nový buffer se alokuje až při dalším zápisu (po posledním bloku vůbec).
        let chunk = std::mem::take(&mut self.buffer);
        self.tx.send(Ok(chunk)).map_err(|_| io::Error::from(io::ErrorKind::BrokenPipe))
    }
}

impl Write for ChannelWriter {
    fn write(&mut self, data: &[u8]) -> io::Result<usize> {
        if self.buffer.capacity() == 0 {
            self.buffer.reserve_exact(CHUNK_SIZE);
        }
        // Do bloku se vejde jen zbytek do CHUNK_SIZE; plný blok se hned odešle.
        let room = CHUNK_SIZE - self.buffer.len();
        let taken = room.min(data.len());
        self.buffer.extend_from_slice(&data[..taken]);
        if self.buffer.len() == CHUNK_SIZE {
            self.send_buffer()?;
        }
        Ok(taken)
    }

    fn flush(&mut self) -> io::Result<()> {
        self.send_buffer()
    }
}

/// Čtecí stream nad kanálem od dekodéru.
///
/// Zná očekávanou velikost položky: kanál zavřený dřív, než přišla všechna
/// data (dekodér skončil bez chyby, ale předčasně), je chyba, ne konec souboru –
/// kopie by jinak potichu vznikla uříznutá.
pub(crate) struct ChannelReader {
    rx: Receiver<Chunk>,
    current: Vec<u8>,
    pos: usize,
    /// Bajty, které ještě mají přijít podle velikosti z metadat archivu.
    remaining: u64,
    /// Kanál je zavřený (všechna data přebraná nebo chyba nahlášená).
    finished: bool,
}

impl ChannelReader {
    /// Počká na první blok dat (nebo chybu) od dekodéru. Chybné heslo či
    /// poškozená data se tak většinou ohlásí už při otevření položky jako
    /// chyba jádra s vlastním kódem (UI se pak zeptá na heslo znovu).
    ///
    /// Parametry:
    /// - `rx` – příjemce kanálu čtené položky,
    /// - `expected_size` – velikost položky podle metadat archivu.
    pub(crate) fn open(rx: Receiver<Chunk>, expected_size: u64) -> SalResult<ChannelReader> {
        let mut reader = ChannelReader { rx, current: Vec::new(), pos: 0, remaining: expected_size, finished: false };
        reader.receive().map_err(SalError::from)?;
        Ok(reader)
    }

    /// Převezme další zprávu z kanálu do `current` (u konce dat ověří velikost).
    fn receive(&mut self) -> io::Result<()> {
        match self.rx.recv() {
            Ok(Ok(chunk)) => {
                self.remaining = self.remaining.saturating_sub(chunk.len() as u64);
                self.current = chunk;
                self.pos = 0;
                Ok(())
            }
            Ok(Err(error)) => {
                self.finished = true;
                Err(io::Error::other(error))
            }
            Err(_) => {
                self.finished = true;
                self.current.clear();
                self.pos = 0;
                if self.remaining > 0 {
                    return Err(io::Error::other(SalError::Io(crate::i18n::tr(
                        "Data položky v archivu skončila předčasně (poškozený archiv?).",
                    ))));
                }
                Ok(())
            }
        }
    }
}

impl Read for ChannelReader {
    fn read(&mut self, buf: &mut [u8]) -> io::Result<usize> {
        // Prázdný blok (dekodér poslal 0 bajtů) se přeskočí – 0 znamená jen konec dat.
        while self.pos >= self.current.len() {
            if self.finished {
                return Ok(0);
            }
            self.receive()?;
        }
        let available = &self.current[self.pos..];
        let count = available.len().min(buf.len());
        buf[..count].copy_from_slice(&available[..count]);
        self.pos += count;
        Ok(count)
    }
}

impl VfsReadStream for ChannelReader {}

/// Stav vlákna dekodéru sdílený s VFS.
#[derive(Default)]
struct WorkerState {
    /// Nejmenší pořadí položky, kterou vlákno ještě umí vydat (dekodér jen
    /// vpřed je za všemi menšími; jinak se nesleduje).
    next_index: usize,
    /// Vlákno právě vydává položku (další požadavek by čekal na její dočtení).
    busy: bool,
    /// Vlákno skončilo (konec dat, chyba, nečinnost) – nepoužitelné.
    dead: bool,
}

/// Pohled vlákna dekodéru na sdílený stav (uvolnění po položce, konec).
#[derive(Clone)]
pub(crate) struct WorkerContext(Arc<Mutex<WorkerState>>);

impl WorkerContext {
    /// Položka je vydaná – vlákno přijme další požadavek. Volat dřív, než se
    /// zavře kanál položky (= konec dat): čtenář, který hned otevře další
    /// položku, vlákno zastihne volné.
    pub(crate) fn set_idle(&self) {
        if let Ok(mut state) = self.0.lock() {
            state.busy = false;
        }
    }

    /// Vlákno končí – další požadavky půjdou na nové.
    pub(crate) fn set_dead(&self) {
        if let Ok(mut state) = self.0.lock() {
            state.dead = true;
        }
    }
}

/// Ovládání vlákna dekodéru: fronta požadavků a sdílený stav.
///
/// Typové parametry: `K` – klíč, pro který vlákno dekóduje (heslo, u 7z
/// i blok; jiný klíč = nové vlákno), `R` – požadavek na položku.
pub(crate) struct DecoderWorker<K, R> {
    key: K,
    /// Dekodér umí jen vpřed (7z blok): položku před `next_index` nevydá.
    forward_only: bool,
    requests: Sender<R>,
    state: Arc<Mutex<WorkerState>>,
}

impl<K: PartialEq, R: Send + 'static> DecoderWorker<K, R> {
    /// Spustí vlákno dekodéru.
    ///
    /// Parametry:
    /// - `key` – klíč vlákna (viz popis typu),
    /// - `forward_only` – dekodér umí jen vpřed,
    /// - `body` – tělo vlákna; dostane frontu požadavků a pohled na stav
    ///   (po vydání položky volá `set_idle`, před koncem `set_dead`).
    pub(crate) fn spawn(key: K, forward_only: bool, body: impl FnOnce(Receiver<R>, WorkerContext) + Send + 'static) -> Self {
        let (requests, receiver) = std::sync::mpsc::channel();
        let state = Arc::new(Mutex::new(WorkerState::default()));
        let context = WorkerContext(Arc::clone(&state));
        std::thread::spawn(move || {
            body(receiver, context.clone());
            context.set_dead();
        });
        DecoderWorker { key, forward_only, requests, state }
    }

    /// Umí vlákno hned vydat položku `index` s klíčem `key` (žije, nic
    /// nevydává, dekodér jen vpřed je ještě před položkou)?
    fn can_serve(&self, key: &K, index: usize) -> bool {
        self.key == *key
            && self
                .state
                .lock()
                .map(|state| !state.dead && !state.busy && (!self.forward_only || state.next_index <= index))
                .unwrap_or(false)
    }

    /// Pošle požadavek na položku `index`; false = vlákno už skončilo.
    fn request(&self, index: usize, request: R) -> bool {
        if let Ok(mut state) = self.state.lock() {
            state.busy = true;
            state.next_index = index + 1;
        }
        self.requests.send(request).is_ok()
    }
}

/// Pošle požadavek na položku vláknu ze slotu VFS, které ho umí vyřídit,
/// jinak spustí nové (a uloží ho do slotu), a vrátí příjemce dat položky.
///
/// Parametry:
/// - `slot` – poslední vlákno dekodéru VFS,
/// - `key`, `index` – klíč a pořadí položky (viz `DecoderWorker`),
/// - `start` – spuštění nového vlákna pro `key`,
/// - `make_request` – požadavek s odesílací stranou kanálu položky.
pub(crate) fn request_entry<K: PartialEq, R: Send + 'static>(
    slot: &Mutex<Option<DecoderWorker<K, R>>>,
    key: &K,
    index: usize,
    start: impl Fn() -> DecoderWorker<K, R>,
    make_request: impl Fn(SyncSender<Chunk>) -> R,
) -> SalResult<Receiver<Chunk>> {
    let internal_error = || SalError::Io(crate::i18n::tr("Interní chyba jádra (neošetřená panika)."));
    let mut worker = slot.lock().map_err(|_| internal_error())?;
    // Dva pokusy: stávající vlákno mohlo skončit mezi kontrolou a požadavkem.
    for _ in 0..2 {
        if !worker.as_ref().is_some_and(|current| current.can_serve(key, index)) {
            *worker = Some(start());
        }
        let (tx, rx) = chunk_channel();
        if worker.as_ref().is_some_and(|current| current.request(index, make_request(tx))) {
            return Ok(rx);
        }
        *worker = None;
    }
    Err(SalError::Io(crate::i18n::tr("Archiv nejde přečíst (dekodér skončil).")))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_writer_to_reader_roundtrip() {
        let (tx, rx) = chunk_channel();
        let data: Vec<u8> = (0..(CHUNK_SIZE * 3 + 17)).map(|i| (i % 251) as u8).collect();
        let expected = data.clone();
        let producer = std::thread::spawn(move || {
            let mut writer = ChannelWriter::new(tx);
            writer.write_all(&data).unwrap();
            writer.flush().unwrap();
        });
        let mut reader = ChannelReader::open(rx, expected.len() as u64).unwrap();
        let mut out = Vec::new();
        reader.read_to_end(&mut out).unwrap();
        producer.join().unwrap();
        assert_eq!(out, expected);
    }

    #[test]
    fn test_error_and_truncation_are_reported() {
        // Chyba hned na začátku se vrátí už z open jako chyba jádra.
        let (tx, rx) = chunk_channel();
        tx.send(Err(SalError::InvalidPassword)).unwrap();
        assert_eq!(ChannelReader::open(rx, 10).err(), Some(SalError::InvalidPassword));

        // Kanál zavřený před koncem dat podle velikosti = chyba, ne konec souboru.
        let (tx, rx) = chunk_channel();
        tx.send(Ok(b"abc".to_vec())).unwrap();
        drop(tx);
        let mut reader = ChannelReader::open(rx, 10).unwrap();
        let mut out = Vec::new();
        assert!(reader.read_to_end(&mut out).is_err());

        // Chyba uprostřed dat se přes Read dostane zpět jako původní chyba jádra.
        let (tx, rx) = chunk_channel();
        tx.send(Ok(b"abc".to_vec())).unwrap();
        tx.send(Err(SalError::PasswordRequired)).unwrap();
        let mut reader = ChannelReader::open(rx, 10).unwrap();
        let error = reader.read_to_end(&mut Vec::new()).unwrap_err();
        assert_eq!(SalError::from(error), SalError::PasswordRequired);
    }

    #[test]
    fn test_writer_reports_closed_reader() {
        let (tx, rx) = chunk_channel();
        drop(rx);
        let mut writer = ChannelWriter::new(tx);
        let big = vec![0u8; CHUNK_SIZE];
        assert_eq!(writer.write_all(&big).unwrap_err().kind(), io::ErrorKind::BrokenPipe);
    }
}
