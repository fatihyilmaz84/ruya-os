"""The percentile of the measuring scripts (dell-perf-stats.py, dell-perf-latency.py, dell-motion-latency.py), one rule
for all. Named vm_* so that whatever copies the scripts' modules to a console takes it along."""


def rank(sorted_values, p):
    """Nearest-rank percentile (ceil(p * n)-th of the sorted values, p from 0 to 1), in integers of 1/1000."""
    n = len(sorted_values)
    return sorted_values[max(1, -(-n * round(p * 1000) // 1000)) - 1]
