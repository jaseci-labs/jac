impl SurfaceEntry.is_exposed -> bool {
    return self.exposure != "private";
}

impl SurfaceEntry.requires_auth -> bool {
    return self.exposure != "public";
}

impl SurfaceEntry.is_served -> bool {
    return self.is_exposed() and self.placement != "client";
}

impl SurfaceEntry.to_dict -> dict[str, any] {
    return {
        "kind": self.kind,
        "exposure": self.exposure,
        "placement": self.placement,
        "module": self.module,
        "src": self.src,
        "explicit_access": self.explicit_access,
        "route": self.route,
        "scheduled": self.scheduled,
        "reflect": self.reflect,
        "qualified": self.qualified
    };
}

impl SurfaceEntry.from_dict(name: str, rec: dict[str, any]) -> SurfaceEntry {
    return SurfaceEntry(
        name=str(name),
        kind=str(rec.get("kind") or ""),
        exposure=str(rec.get("exposure") or "private"),
        placement=str(rec.get("placement") or "server"),
        module=str(rec.get("module") or ""),
        src=str(rec.get("src") or ""),
        explicit_access=bool(rec.get("explicit_access", True)),
        route=dict(rec["route"]) if isinstance(rec.get("route"), dict) else None,
        scheduled=bool(rec.get("scheduled", False)),
        reflect=bool(rec.get("reflect", "route" not in rec)),
        qualified=str(rec.get("qualified") or "")
    );
}

impl module_source(path: str, `root: str) -> str {
    import os;
    return os.path.relpath(os.path.realpath(path), os.path.realpath(`root)).replace(
        os.sep, "/"
    );
}

impl qualified_name(src: str, name: str) -> str {
    module = src[:-len(".jac")] if src.endswith(".jac") else src;
    parts = [
        part
        for part in module.split("/")
        if part not in ("", ".", "..")
    ];
    return ".".join([*parts, name]);
}

impl declared_name(served: str) -> str {
    return served.rsplit(".", 1)[-1];
}
