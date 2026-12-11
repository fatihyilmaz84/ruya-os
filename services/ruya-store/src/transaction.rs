//! Flatpak transactions through libflatpak (Linux): install, update, rollback and uninstall on the
//! system installation, with the bytes, download sizes and progress libflatpak reports and a
//! cancel through its `GCancellable` (ADR-026, RUY-27's spike: the `flatpak` command prints no
//! byte counts, and with `--noninteractive` no progress at all).
//!
//! Each transaction runs on a thread of its own with its own glib `MainContext` (libflatpak runs
//! the transaction on the thread-default context and emits its signals there). What the signals
//! report goes back to the caller's thread over a channel, where `progress` is called; the caller
//! returns when the transaction has ended. The `ready` signal (resolved, nothing fetched or
//! deployed yet) sends the metadata the app is about to deploy the same way and waits for the
//! caller's `ready` to answer (`Flatpak::run`: the sandbox floor is written before the deploy,
//! ADR-048 A15 amendment (b)). Before that, the signal's handler holds every operation to the
//! image's reserved refs (`reserved_refusal`, read from `ruya_flatpak::reserved::RESERVED_REFS`
//! once per transaction; ADR-048 A15 amendment (l).6 and (m)).

use std::cell::RefCell;
use std::rc::Rc;
use std::sync::mpsc::{self, Sender};

use libflatpak::prelude::*;
use libflatpak::{gio, glib};

use crate::app::{valid_branch, valid_commit, valid_remote_name};
use crate::flatpak::{
    classify_error, installed_ref_of, metadata_to_check, reserved_refusal, Cancel, FlatpakError,
    InstalledRef, Operation, Phase, Progress, Ready, ResolvedOp, Tally,
};
use ruya_flatpak::reserved::{ReservedRefs, RESERVED_REFS};
use ruya_flatpak::valid_app_id;

/// libflatpak's progress signals at most this often (milliseconds); the service samples once a
/// second.
const UPDATE_MS: u32 = 500;

/// What the transaction's thread sends to the caller's.
enum Report {
    Progress(Progress),
    /// The `ready` signal's metadata texts (`metadata_to_check`) and where the caller's answer
    /// goes; the signal handler waits for it.
    Ready(Vec<String>, Sender<Result<(), String>>),
}

/// Runs `op` to its end. `cancel` stops it (`FlatpakError::Cancelled`): libflatpak leaves the
/// objects fetched so far in the repository's staging directory for this boot.
pub fn run(
    op: &Operation,
    cancel: &Cancel,
    progress: &mut dyn FnMut(Progress),
    ready: &mut Ready<'_>,
) -> Result<(), FlatpakError> {
    check(op)?;
    let cancellable = gio::Cancellable::new();
    {
        let cancellable = cancellable.clone();
        cancel.on_cancel(Box::new(move || cancellable.cancel()));
    }
    let (tx, rx) = mpsc::channel::<Report>();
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
        match report {
            Report::Progress(report) => progress(report),
            Report::Ready(metadata, answer) => {
                let _ = answer.send(metadata.iter().try_for_each(|m| ready(m)));
            }
        }
    }
    let result = worker.join().unwrap_or_else(|_| {
        Err(FlatpakError::Other(
            "the transaction thread panicked".into(),
        ))
    });
    // The token outlives this run in no one's hands, but keep it from holding the cancellable.
    cancel.clear();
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
    tx: Sender<Report>,
) -> Result<(), FlatpakError> {
    let context = glib::MainContext::new();
    context
        .with_thread_default(|| transact(op, cancellable, tx))
        .map_err(|e| FlatpakError::Other(format!("no main context: {e}")))?
}

fn phase_of(kind: libflatpak::TransactionOperationType) -> Phase {
    match kind {
        libflatpak::TransactionOperationType::Uninstall => Phase::Remove,
        libflatpak::TransactionOperationType::Update => Phase::Update,
        _ => Phase::Download,
    }
}

/// The `ready` hook's view of libflatpak's resolved operation.
fn resolved(operation: &libflatpak::TransactionOperation) -> ResolvedOp {
    use libflatpak::TransactionOperationType as Type;
    ResolvedOp {
        reference: operation
            .get_ref()
            .map(|r| r.to_string())
            .unwrap_or_default(),
        remote: operation
            .remote()
            .map(|r| r.to_string())
            .unwrap_or_default(),
        // Anything but an uninstall (an unknown type too) may deploy.
        deploys: !matches!(operation.operation_type(), Type::Uninstall),
        skipped: operation.is_skipped(),
        metadata: operation.metadata().map(|k| k.to_data().to_string()),
    }
}

fn transact(
    op: &Operation,
    cancellable: &gio::Cancellable,
    tx: Sender<Report>,
) -> Result<(), FlatpakError> {
    let installation =
        libflatpak::Installation::new_system(gio::Cancellable::NONE).map_err(|e| mapped(&e))?;
    let transaction =
        libflatpak::Transaction::for_installation(&installation, gio::Cancellable::NONE)
            .map_err(|e| mapped(&e))?;
    // Nobody is asked anything: a question libflatpak would put takes its default.
    transaction.set_no_interaction(true);
    match op {
        Operation::Install { id, remote, branch } => transaction.add_install(
            remote,
            &format!("app/{id}/{}/{branch}", default_arch()),
            &[],
        ),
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

    // All the handlers run on this thread (the transaction's main context).
    let tally = Rc::new(RefCell::new(Tally::default()));
    // The first fatal error an operation reported (run() then only says it was aborted).
    let first_error: Rc<RefCell<Option<glib::Error>>> = Rc::default();
    // Why the ready hook stopped the transaction (run() then only says it was aborted).
    let ready_error: Rc<RefCell<Option<String>>> = Rc::default();
    // The image's reserved refs, read once per transaction; a file that cannot be read refuses
    // every deploy (`reserved_refusal`).
    let reserved = read_reserved();
    {
        let tally = tally.clone();
        let tx = tx.clone();
        let app = op.app().to_owned();
        let ready_error = ready_error.clone();
        transaction.connect_ready(move |t| {
            let operations = t.operations();
            let ops: Vec<ResolvedOp> = operations.iter().map(resolved).collect();
            let answer = reserved_refusal(reserved.as_ref().map_err(String::as_str), &ops)
                .and_then(|()| metadata_to_check(&app, &ops))
                .and_then(|metadata| {
                    let (answer_tx, answer_rx) = mpsc::channel();
                    tx.send(Report::Ready(metadata, answer_tx))
                        .map_err(|_| "the transaction's caller is gone".to_owned())?;
                    answer_rx
                        .recv()
                        .map_err(|_| "the transaction's caller did not answer".to_owned())?
                });
            if let Err(reason) = answer {
                *ready_error.borrow_mut() = Some(reason);
                return false;
            }
            let sizes: Vec<u64> = operations.iter().map(|o| o.download_size()).collect();
            let mut tally = tally.borrow_mut();
            tally.ready(&sizes);
            let _ = tx.send(Report::Progress(tally.report(0)));
            true
        });
    }
    {
        let tally = tally.clone();
        let tx = tx.clone();
        transaction.connect_new_operation(move |_, operation, progress| {
            tally.borrow_mut().start_operation(
                operation.download_size(),
                phase_of(operation.operation_type()),
            );
            progress.set_update_frequency(UPDATE_MS);
            let tally = tally.clone();
            let tx = tx.clone();
            progress.connect_changed(move |p| {
                let mut tally = tally.borrow_mut();
                tally.transferred(p.bytes_transferred());
                let _ = tx.send(Report::Progress(tally.report(p.progress())));
            });
        });
    }
    {
        let tally = tally.clone();
        transaction.connect_operation_done(move |_, _, _, _| {
            tally.borrow_mut().operation_done();
        });
    }
    {
        let first_error = first_error.clone();
        transaction.connect_operation_error(move |_, _, error, details| {
            // libflatpak-sys 0.7 defines FLATPAK_TRANSACTION_ERROR_DETAILS_NON_FATAL = 1 (lib.rs),
            // and the generated libflatpak 0.7 names that bit `TransactionErrorDetails::FATAL`
            // (auto/flags.rs: `const FATAL = ffi::FLATPAK_TRANSACTION_ERROR_DETAILS_NON_FATAL`).
            // The C constant is tested here, so the misleading name cannot invert the rule.
            let non_fatal =
                details.bits() & libflatpak::ffi::FLATPAK_TRANSACTION_ERROR_DETAILS_NON_FATAL != 0;
            if !non_fatal {
                first_error
                    .borrow_mut()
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
            let _ = tx.send(Report::Progress(last));
            Ok(())
        }
        Err(err) if err.matches(gio::IOErrorEnum::Cancelled) || cancellable.is_cancelled() => {
            Err(FlatpakError::Cancelled)
        }
        // The hook's own reason, not libflatpak's "Aborted by user".
        Err(_) if ready_error.borrow().is_some() => Err(FlatpakError::Other(
            ready_error.borrow_mut().take().unwrap_or_default(),
        )),
        Err(err) => {
            let first = first_error.borrow_mut().take();
            Err(mapped(first.as_ref().unwrap_or(&err)))
        }
    }
}

/// The image's reserved refs (`ruya_flatpak::reserved`), or why they cannot be read.
fn read_reserved() -> Result<ReservedRefs, String> {
    let text =
        std::fs::read_to_string(RESERVED_REFS).map_err(|e| format!("{RESERVED_REFS}: {e}"))?;
    ReservedRefs::parse(&text).map_err(|e| format!("{RESERVED_REFS}: {e}"))
}

/// The full ref of the installed app `id` ("app/<id>/<arch>/<branch>"), whatever its branch
/// (`installed_ref_of`). `get_installed_ref` with no branch looks up `master` only, which missed
/// every `stable` app (RUY-1316).
fn installed_ref(
    installation: &libflatpak::Installation,
    id: &str,
) -> Result<String, FlatpakError> {
    let refs: Vec<InstalledRef> = installation
        .list_installed_refs_by_kind(libflatpak::RefKind::App, gio::Cancellable::NONE)
        .map_err(|e| mapped(&e))?
        .iter()
        .filter_map(|r| {
            Some(InstalledRef {
                id: r.name()?.to_string(),
                arch: r.arch()?.to_string(),
                branch: r.branch()?.to_string(),
            })
        })
        .collect();
    installed_ref_of(&refs, id, &default_arch())
}

/// The machine's Flatpak arch.
fn default_arch() -> String {
    libflatpak::functions::default_arch().map_or_else(|| "x86_64".to_owned(), |a| a.to_string())
}

/// libflatpak's error as the contract's: its own error codes where they say it, else the text
/// (`classify_error`, which also knows OSTree's and libcurl's messages). The message always goes
/// along as the detail.
fn mapped(err: &glib::Error) -> FlatpakError {
    let detail = || err.message().to_owned();
    if err.matches(gio::IOErrorEnum::Cancelled) {
        return FlatpakError::Cancelled;
    }
    if err.matches(gio::IOErrorEnum::NoSpace) {
        return FlatpakError::DiskFull(detail());
    }
    match err.kind::<libflatpak::Error>() {
        Some(libflatpak::Error::OutOfSpace) => FlatpakError::DiskFull(detail()),
        Some(libflatpak::Error::RuntimeNotFound) => FlatpakError::MissingRuntime(detail()),
        Some(libflatpak::Error::Untrusted) => FlatpakError::Signature(detail()),
        _ => classify_error(err.message()),
    }
}
