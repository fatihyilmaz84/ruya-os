//! What every service with ADR-026 v2 jobs needs the same way: the job-table file that keeps its
//! jobs across a restart, with one policy for a damaged file (`table`, RUY-1330), the served job
//! record and its `a{sv}` (`record`, RUY-1312), the one pacing of `JobChanged` (`pace`,
//! RUY-1384), the smoothed download rate of a job and its ETA (`rate`, RUY-29) and the per-day
//! totals behind `GetDownloadStats` (`ledger`). Pure apart from
//! `table::TableFile` and `ledger::load`; the caller owns the files' paths, how long days are
//! kept, and writing the ledger.

pub mod ledger;
pub mod pace;
pub mod rate;
pub mod record;
pub mod table;
