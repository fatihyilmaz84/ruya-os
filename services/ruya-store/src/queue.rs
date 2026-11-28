//! The one transaction queue (spec 03 §4.3): jobs run one at a time in queue order, and an app
//! with a job queued, running or paused refuses another with `busy`. A paused job keeps no place
//! in the queue (it does not hold it); ResumeJob puts it first. MoveJob reorders the queued jobs.
//! Pure state, no threads: the service takes the next job when the previous one has stopped.

use std::collections::VecDeque;

use crate::flatpak::Operation;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Job {
    /// Opaque to clients ("job-1").
    pub id: String,
    pub op: Operation,
}

/// Why `move_to` refused.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum MoveRefused {
    /// The job is not queued (running, paused, finished or unknown).
    NotQueued,
    /// Position 0 or above the number of queued jobs.
    Invalid,
}

#[derive(Debug, Default)]
pub struct Queue {
    pending: VecDeque<Job>,
    running: Option<Job>,
    paused: Vec<Job>,
    counter: u64,
}

impl Queue {
    /// An empty queue whose next job is numbered after `counter` (names are never reused, also
    /// across a restart of the service).
    pub fn starting_at(counter: u64) -> Self {
        Queue {
            counter,
            ..Queue::default()
        }
    }

    /// The number of the job queued last.
    pub fn counter(&self) -> u64 {
        self.counter
    }

    /// Queues a transaction; `None` when the app already has a job queued, running or paused.
    pub fn enqueue(&mut self, op: Operation) -> Option<String> {
        if self.busy(op.app()) {
            return None;
        }
        self.counter += 1;
        let id = format!("job-{}", self.counter);
        self.pending.push_back(Job { id: id.clone(), op });
        Some(id)
    }

    /// A job a previous run of the service left paused, back where it was.
    pub fn restore_paused(&mut self, job: Job) {
        if !self.busy(job.op.app()) {
            self.paused.push(job);
        }
    }

    pub fn busy(&self, app: &str) -> bool {
        self.running
            .iter()
            .chain(self.pending.iter())
            .chain(self.paused.iter())
            .any(|j| j.op.app() == app)
    }

    /// Starts the first queued job unless one is running.
    pub fn take_next(&mut self) -> Option<Job> {
        if self.running.is_some() {
            return None;
        }
        let job = self.pending.pop_front()?;
        self.running = Some(job.clone());
        Some(job)
    }

    /// The running job ended (finished, cancelled or failed).
    pub fn finish(&mut self, id: &str) {
        if self.running.as_ref().is_some_and(|j| j.id == id) {
            self.running = None;
        }
    }

    /// The running job stopped for a pause: it waits among the paused ones, the queue goes on.
    pub fn park(&mut self, id: &str) {
        if self.running.as_ref().is_some_and(|j| j.id == id) {
            if let Some(job) = self.running.take() {
                self.paused.push(job);
            }
        }
    }

    /// A queued job is paused where it is: it leaves the queue. Whether it was queued.
    pub fn pause_queued(&mut self, id: &str) -> bool {
        match self.pending.iter().position(|j| j.id == id) {
            Some(at) => {
                if let Some(job) = self.pending.remove(at) {
                    self.paused.push(job);
                }
                true
            }
            None => false,
        }
    }

    /// A paused job is queued first (position 1). Whether it was paused.
    pub fn resume(&mut self, id: &str) -> bool {
        match self.paused.iter().position(|j| j.id == id) {
            Some(at) => {
                let job = self.paused.remove(at);
                self.pending.push_front(job);
                true
            }
            None => false,
        }
    }

    /// A queued or paused job is dropped (CancelJob). Whether it was there.
    pub fn remove(&mut self, id: &str) -> bool {
        let before = self.pending.len() + self.paused.len();
        self.pending.retain(|j| j.id != id);
        self.paused.retain(|j| j.id != id);
        before != self.pending.len() + self.paused.len()
    }

    /// A queued job moves to `position` (1-based among the queued jobs); the others keep their
    /// order.
    pub fn move_to(&mut self, id: &str, position: u32) -> Result<(), MoveRefused> {
        let at = self
            .pending
            .iter()
            .position(|j| j.id == id)
            .ok_or(MoveRefused::NotQueued)?;
        let to = position as usize;
        if to == 0 || to > self.pending.len() {
            return Err(MoveRefused::Invalid);
        }
        if let Some(job) = self.pending.remove(at) {
            self.pending.insert(to - 1, job);
        }
        Ok(())
    }

    /// 1-based place among the queued jobs, 0 when the job is not queued.
    pub fn position(&self, id: &str) -> u32 {
        self.pending
            .iter()
            .position(|j| j.id == id)
            .map_or(0, |at| at as u32 + 1)
    }

    pub fn running_id(&self) -> Option<&str> {
        self.running.as_ref().map(|j| j.id.as_str())
    }

    pub fn is_idle(&self) -> bool {
        self.running.is_none() && self.pending.is_empty()
    }
}

/// Keeps the progress of one job from going backwards, across its runs too (a resumed
/// transaction counts from its own start).
#[derive(Debug, Default)]
pub struct Monotone {
    last: Option<u32>,
}

impl Monotone {
    /// Continues from what an earlier run of the job reached.
    pub fn from_reached(percent: u32) -> Self {
        Monotone {
            last: (percent > 0).then_some(percent.min(100)),
        }
    }

    /// The percentage to report for a raw one (clamped to 100), or `None` when it would not
    /// move the bar.
    pub fn next(&mut self, percent: u32) -> Option<u32> {
        let percent = percent.min(100);
        match self.last {
            Some(last) if percent <= last => None,
            _ => {
                self.last = Some(percent);
                Some(percent)
            }
        }
    }

    pub fn reached(&self) -> u32 {
        self.last.unwrap_or(0)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn install(id: &str) -> Operation {
        Operation::Install {
            id: id.to_owned(),
            remote: "ruya".to_owned(),
            branch: "stable".to_owned(),
        }
    }

    fn queued(q: &Queue) -> Vec<String> {
        q.pending.iter().map(|j| j.id.clone()).collect()
    }

    #[test]
    fn jobs_run_one_at_a_time_in_order() {
        let mut q = Queue::default();
        let a = q.enqueue(install("org.a.One")).unwrap();
        let b = q.enqueue(install("org.a.Two")).unwrap();
        assert_ne!(a, b);
        assert_eq!(q.take_next().unwrap().id, a);
        assert!(q.take_next().is_none(), "one is running");
        q.finish(&a);
        assert_eq!(q.take_next().unwrap().id, b);
        q.finish(&b);
        assert!(q.take_next().is_none());
        assert!(q.is_idle());
    }

    #[test]
    fn numbering_continues_after_the_given_counter() {
        let mut q = Queue::starting_at(41);
        assert_eq!(q.enqueue(install("org.a.One")).unwrap(), "job-42");
        assert_eq!(q.counter(), 42);
    }

    #[test]
    fn a_second_job_for_the_same_app_is_busy() {
        let mut q = Queue::default();
        let first = q.enqueue(install("org.a.One")).unwrap();
        assert!(q.enqueue(install("org.a.One")).is_none(), "queued");
        assert!(q
            .enqueue(Operation::Uninstall {
                id: "org.a.One".into(),
                delete_data: false
            })
            .is_none());
        q.take_next();
        assert!(q.enqueue(install("org.a.One")).is_none(), "running");
        q.park(&first);
        assert!(q.enqueue(install("org.a.One")).is_none(), "paused");
        assert!(q.remove(&first));
        assert!(q.enqueue(install("org.a.One")).is_some(), "cancelled");
    }

    #[test]
    fn finishing_another_job_changes_nothing() {
        let mut q = Queue::default();
        q.enqueue(install("org.a.One")).unwrap();
        q.take_next().unwrap();
        q.finish("job-99");
        q.park("job-99");
        assert!(q.busy("org.a.One"));
        assert_eq!(q.running_id(), Some("job-1"));
    }

    #[test]
    fn a_paused_job_does_not_hold_the_queue_and_resumes_first() {
        let mut q = Queue::default();
        let a = q.enqueue(install("org.a.One")).unwrap();
        let b = q.enqueue(install("org.a.Two")).unwrap();
        let c = q.enqueue(install("org.a.Three")).unwrap();
        assert_eq!(q.take_next().unwrap().id, a);
        q.park(&a);
        assert_eq!(q.take_next().unwrap().id, b, "the next queued job runs");
        assert!(q.pause_queued(&c));
        assert_eq!(q.position(&c), 0, "a paused job has no place in the queue");
        assert!(!q.pause_queued(&c), "already paused");
        assert!(q.resume(&c));
        assert!(q.resume(&a));
        assert_eq!(
            queued(&q),
            [a.clone(), c.clone()],
            "the last resumed is first"
        );
        assert!(!q.resume(&a), "not paused any more");
        q.finish(&b);
        assert_eq!(q.take_next().unwrap().id, a);
    }

    #[test]
    fn move_reorders_the_queued_jobs_only() {
        let mut q = Queue::default();
        let ids: Vec<String> = ["org.a.A", "org.a.B", "org.a.C", "org.a.D"]
            .iter()
            .map(|a| q.enqueue(install(a)).unwrap())
            .collect();
        let running = q.take_next().unwrap().id;
        assert_eq!(q.move_to(&ids[3], 1), Ok(()));
        assert_eq!(queued(&q), [ids[3].as_str(), &ids[1], &ids[2]]);
        assert_eq!(q.move_to(&ids[3], 3), Ok(()));
        assert_eq!(queued(&q), [ids[1].as_str(), &ids[2], &ids[3]]);
        assert_eq!(q.move_to(&ids[1], 2), Ok(()));
        assert_eq!(queued(&q), [ids[2].as_str(), &ids[1], &ids[3]]);
        assert_eq!(
            (
                q.position(&ids[2]),
                q.position(&ids[1]),
                q.position(&ids[3])
            ),
            (1, 2, 3)
        );
        assert_eq!(q.move_to(&ids[1], 0), Err(MoveRefused::Invalid));
        assert_eq!(q.move_to(&ids[1], 4), Err(MoveRefused::Invalid));
        assert_eq!(q.move_to(&running, 1), Err(MoveRefused::NotQueued));
        assert_eq!(q.move_to("job-99", 1), Err(MoveRefused::NotQueued));
        assert!(q.pause_queued(&ids[3]));
        assert_eq!(q.move_to(&ids[3], 1), Err(MoveRefused::NotQueued), "paused");
    }

    #[test]
    fn a_restored_paused_job_waits_for_its_resume() {
        let mut q = Queue::starting_at(7);
        q.restore_paused(Job {
            id: "job-7".into(),
            op: install("org.a.One"),
        });
        assert!(q.busy("org.a.One"));
        assert!(q.take_next().is_none());
        assert!(q.resume("job-7"));
        assert_eq!(q.take_next().unwrap().id, "job-7");
    }

    #[test]
    fn progress_never_decreases_or_repeats() {
        let mut m = Monotone::default();
        let seen: Vec<_> = [0, 10, 10, 5, 60, 40, 100, 100, 250]
            .into_iter()
            .filter_map(|p| m.next(p))
            .collect();
        assert_eq!(seen, [0, 10, 60, 100]);
        assert_eq!(m.reached(), 100);
        let mut resumed = Monotone::from_reached(40);
        let seen: Vec<_> = [9, 30, 40, 41]
            .into_iter()
            .filter_map(|p| resumed.next(p))
            .collect();
        assert_eq!(seen, [41], "a resumed run starts below where the job was");
        assert_eq!(Monotone::from_reached(0).next(0), Some(0));
    }
}
