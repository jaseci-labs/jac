obj JacAPIServerSchedules(JacAPIServerAdminEndpoint) {
    has scheduler: (Scheduler | None) = None;

    def register_schedules_endpoints -> None;
}
