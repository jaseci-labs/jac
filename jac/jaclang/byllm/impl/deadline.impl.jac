impl CallDeadline.postinit {
    if not self.started_at {
        self.started_at = time.monotonic();
    }
}

impl CallDeadline.remaining -> float | None {
    if self.budget is None {
        return None;
    }
    return self.budget - (time.monotonic() - self.started_at);
}

impl CallDeadline.bound(seconds: float) -> float {
    left = self.remaining();
    if left is None {
        return seconds;
    }
    return max(0.0, min(seconds, left));
}

impl CallDeadline.check {
    left = self.remaining();
    if left is not None and left <= 0 {
        raise self.expired();
    }
}

impl CallDeadline.expired -> LLMTimeout {
    return LLMTimeout(
        message=(
            f"by llm() call to {self.model} did not finish within its "
            f"{self.budget:g}s timeout"
        ),
        model=self.model
    );
}

impl StreamWatch.waiting {
    self.since = time.monotonic();
}

impl StreamWatch.quiet_left -> float {
    return self.idle - (time.monotonic() - self.since);
}

impl StreamWatch.left -> float {
    total = self.deadline.remaining();
    quiet = self.quiet_left();
    return quiet if total is None else min(quiet, total);
}

impl StreamWatch.check {
    if self.left() <= 0 {
        raise self.expired();
    }
}

impl StreamWatch.expired -> LLMTimeout {
    total = self.deadline.remaining();
    if total is not None and total <= self.quiet_left() {
        return self.deadline.expired();
    }
    return LLMTimeout(
        message=(
            f"by llm() call to {self.deadline.model} received no chunk for "
            f"{self.idle:g}s ([byllm.streaming] read_timeout)"
        ),
        model=self.deadline.model
    );
}
