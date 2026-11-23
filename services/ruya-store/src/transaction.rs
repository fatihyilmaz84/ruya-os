//! Flatpak transactions through libflatpak (Linux): install, update, rollback and uninstall on the
//! system installation, with the bytes, download sizes and progress libflatpak reports and a
//! cancel through its `GCancellable` (ADR-026, RUY-27's spike: the `flatpak` command prints no
//! byte counts, and with `--noninteractive` no progress at all).
//!
//! Each transaction runs on a thread of its own with its own glib `MainContext` (libflatpak runs
//! the transaction on the thread-default context and emits its signals there). What the signals
//! report goes back to the caller's thread over a channel, where `progress` is called; the caller
//! returns when the transaction has ended.

use std::cell::RefCell;
use std::rc::Rc;
use std::sync::mpsc::{self, Sender};

use libflatpak::prelude::*;
use libflatpak::{gio, glib};

use crate::app::{valid_branch, valid_commit, valid_remote_name};
use crate::flatpak::{classify_error, Cancel, FlatpakError, Operation, Phase, Progress};
use ruya_flatpak::valid_app_id;

/// libflatpak's progress signals at most this often (milliseconds); the service samples once a
/// second.
const UPDATE_MS: u32 = 500;

/// Runs `op` to its end. `cancel` stops it (`FlatpakError::Cancelled`): libflatpak leaves the
/// objects fetched so far in the repository's staging directory for this boot.
pub fn run(
    op: &Operation,
    cancel: &Cancel,
    progress: &mut dyn FnMut(Progress),
) -> Result<(), FlatpakError> {
    check(op)?;
    let cancellable = gio::Cancellable::new();
    {
        let cancellable = cancellable.clone();
        cancel.on_cancel(Box::new(move || cancellable.cancel()));
    }
    let (tx, rx) = mpsc::channel::<Progress>();
    let worker = {
        let op = op.clone();
        let cancellable = cancellable.clone();
        std::thread::Builder::new()
            .name("flatpak-transaction".to_owned())
            .spawn(move || in_own_context(&op, &cancellable, tx))
            .map_err(|e| FlatpakError::Other(format!("no transaction thread: {e}")))?
    };
    // The channel ends when the thread has dropped its sender: the transaction is over.
    for report in rx {
        progress(report);
    }
    let result = worker.join().unwrap_or_else(|_| {
        Err(FlatpakError::Other(
            "the transaction thread panicked".into(),
        ))
    });
    // The token outlives this run in no one's hands, but keep it from holding the cancellable.
    cancel.on_cancel(Box::new(|| {}));
    result
}

/// Every id, remote, branch and commit that reaches libflatpak is checked first.
fn check(op: &Operation) -> Result<(), FlatpakError> {
    let ok = valid_app_id(op.app())
        && match op {
            Operation::Install { remote, branch, .. } => {
                valid_remote_name(remote) && valid_branch(branch)
            }
            Operation::Rollback { commit, .. } => valid_commit(commit),
            Operation::Uninstall { .. } | Operation::Update { .. } => true,
        };
    if ok {
        Ok(())
    } else {
        Err(FlatpakError::Other("refused argument".to_owned()))
    }
}

fn in_own_context(
    op: &Operation,
    cancellable: &gio::Cancellable,
    tx: Sender<Progress>,
) -> Result<(), FlatpakError> {
    let context = glib::MainContext::new();
    context
        .with_thread_default(|| transact(op, cancellable, tx))
        .map_err(|e| FlatpakError::Other(format!("no main context: {e}")))?
}

/// The numbers of one transaction, kept by its signal handlers (all on this thread).
#[derive(Default)]
struct Tally {
    /// The operations' download sizes added up (`ready`), 0 = unknown.
    total: u64,
    operations: u32,
    /// Bytes of the operations that are done, and of the one running.
    done_bytes: u64,
    current_bytes: u64,
    current_size: u64,
    current_phase: Option<Phase>,
    finished_operations: u32,
    /// The first fatal error an operation reported (run() then only says it was aborted).
    error: Option<glib::Error>,
}

impl Tally {
    fn report(&self, op_percent: i32) -> Progress {
        let operations = self.operations.max(1);
        let op_percent = op_percent.clamp(0, 100) as u32;
        let percent = (self.finished_operations.min(operations) * 100 + op_percent) / operations;
        let phase = match self.current_phase {
            // An install fetches first; once its bytes are in (or it needs none), it deploys.
            Some(Phase::Download)
                if self.current_size == 0 || self.current_bytes >= self.current_size =>
            {
                Phase::Install
            }
            Some(phase) => phase,
            None => Phase::Download,
        };
        Progress {
            percent: percent.min(100),
            phase,
            bytes: self.done_bytes + self.current_bytes,
            total: self.total,
        }
    }
}

fn phase_of(kind: libflatpak::TransactionOperationType) -> Phase {
    match kind {
        libflatpak::TransactionOperationType::Uninstall => Phase::Remove,
        libflatpak::TransactionOperationType::Update => Phase::Update,
        _ => Phase::Download,
    }
}

fn transact(
    op: &Operation,
    cancellable: &gio::Cancellable,
    tx: Sender<Progress>,
) -> Result<(), FlatpakError> {
    let installation =
        libflatpak::Installation::new_system(gio::Cancellable::NONE).map_err(|e| mapped(&e))?;
    let transaction =
        libflatpak::Transaction::for_installation(&installation, gio::Cancellable::NONE)
            .map_err(|e| mapped(&e))?;
    // Nobody is asked anything: a question libflatpak would put takes its default.
    transaction.set_no_interaction(true);
    match op {
        Operation::Install { id, remote, branch } => {
            let arch = libflatpak::functions::default_arch()
                .map_or_else(|| "x86_64".to_owned(), |a| a.to_string());
            transaction.add_install(remote, &format!("app/{id}/{arch}/{branch}"), &[])
        }
        Operation::Update { id } => {
            transaction.add_update(&installed_ref(&installation, id)?, &[], None)
        }
        Operation::Rollback { id, commit } => {
            transaction.add_update(&installed_ref(&installation, id)?, &[], Some(commit))
        }
        Operation::Uninstall { id, .. } => {
            transaction.add_uninstall(&installed_ref(&installation, id)?)
        }
    }
    .map_err(|e| mapped(&e))?;

    let tally = Rc::new(RefCell::new(Tally::default()));
    {
        let tally = tally.clone();
        let tx = tx.clone();
        transaction.connect_ready(move |t| {
            let operations = t.operations();
            let mut tally = tally.borrow_mut();
            tally.operations = u32::try_from(operations.len()).unwrap_or(u32::MAX);
            tally.total = operations.iter().map(|o| o.download_size()).sum();
            let _ = tx.send(tally.report(0));
            true
        });
    }
    {
        let tally = tally.clone();
        let tx = tx.clone();
        transaction.connect_new_operation(move |_, operation, progress| {
            {
                let mut tally = tally.borrow_mut();
                tally.current_bytes = 0;
                tally.current_size = operation.download_size();
                tally.current_phase = Some(phase_of(operation.operation_type()));
            }
            progress.set_update_frequency(UPDATE_MS);
            let tally = tally.clone();
            let tx = tx.clone();
            progress.connect_changed(move |p| {
                let mut tally = tally.borrow_mut();
                tally.current_bytes = p.bytes_transferred();
                let _ = tx.send(tally.report(p.progress()));
            });
        });
    }
    {
        let tally = tally.clone();
        transaction.connect_operation_done(move |_, _, _, _| {
            let mut tally = tally.borrow_mut();
            let bytes = std::mem::take(&mut tally.current_bytes);
            tally.done_bytes += bytes;
            tally.finished_operations += 1;
        });
    }
    {
        let tally = tally.clone();
        transaction.connect_operation_error(move |_, _, error, details| {
            // The bindings call FLATPAK_TRANSACTION_ERROR_DETAILS_NON_FATAL `FATAL`.
            let non_fatal = details.contains(libflatpak::TransactionErrorDetails::FATAL);
            if !non_fatal {
                tally
                    .borrow_mut()
                    .error
                    .get_or_insert_with(|| error.clone());
            }
            // Go on after a non-fatal error (a related ref), stop at a fatal one.
            non_fatal
        });
    }
    // A remote a flatpakref would add is never added (the Store installs from its sources only).
    transaction.connect_add_new_remote(|_, _, _, _, _| false);

    let result = transaction.run(Some(cancellable));
    let last = tally.borrow().report(100);
    match result {
        Ok(()) => {
            let _ = tx.send(last);
            Ok(())
        }
        Err(err) if err.matches(gio::IOErrorEnum::Cancelled) || cancellable.is_cancelled() => {
            Err(FlatpakError::Cancelled)
        }
        Err(err) => {
            let first = tally.borrow_mut().error.take();
            Err(mapped(first.as_ref().unwrap_or(&err)))
        }
    }
}

/// The full ref of an installed app ("app/<id>/<arch>/<branch>").
fn installed_ref(
    installation: &libflatpak::Installation,
    id: &str,
) -> Result<String, FlatpakError> {
    let installed = installation
        .installed_ref(
            libflatpak::RefKind::App,
            id,
            None,
            None,
            gio::Cancellable::NONE,
        )
        .map_err(|e| mapped(&e))?;
    installed
        .format_ref()
        .map(|r| r.to_string())
        .ok_or_else(|| FlatpakError::Other(format!("{id}: no ref")))
}

/// libflatpak's error as the contract's: its own error codes where they say it, else the text
/// (`classify_error`, which also knows OSTree's and libcurl's messages).
fn mapped(err: &glib::Error) -> FlatpakError {
    if err.matches(gio::IOErrorEnum::Cancelled) {
        return FlatpakError::Cancelled;
    }
    if err.matches(gio::IOErrorEnum::NoSpace) {
        return FlatpakError::DiskFull;
    }
    match err.kind::<libflatpak::Error>() {
        Some(libflatpak::Error::OutOfSpace) => FlatpakError::DiskFull,
        Some(libflatpak::Error::RuntimeNotFound) => FlatpakError::MissingRuntime,
        Some(libflatpak::Error::Untrusted) => FlatpakError::Signature,
        _ => classify_error(err.message()),
    }
}
