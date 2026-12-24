impl FirebaseSSOProvider.postinit {
    if not self.project_id {
        raise ValueError(
            "Firebase SSO requires a project_id. "
            "Set [scale.sso.firebase] project_id in jac.toml "
            f"or {firebase_project_id_env_hint()}"
        );
    }
    if not HAS_FIREBASE_ADMIN {
        require_optional("firebase_admin", "storage.firebase");
    }
    fa: any = firebase_admin;
    cred_mod: any = credentials;

    app_name = f"jac_sso_{self.project_id}";
    try {
        self._app = fa.get_app(name=app_name);
    } except ValueError {
        cred = cred_mod.ApplicationDefault();
        self._app = fa.initialize_app(
            cred, {'projectId': self.project_id}, name=app_name
        );
    }
}

impl FirebaseSSOProvider.handle_id_token(id_token: str) -> SSOUserInfo {
    if not id_token {
        raise ValueError("Missing 'id_token'.");
    }

    import asyncio;
    import functools;

    auth_mod: any = auth;
    decoded: any = await asyncio.to_thread(
        functools.partial(
            auth_mod.verify_id_token, id_token, app=self._app, check_revoked=True
        )
    );

    email = decoded.get("email");
    if not email {
        raise RuntimeError(
            "Firebase ID token does not contain an email claim. "
            "Anonymous Firebase Auth is not supported by Jac SSO — link an "
            "email/password, phone, or federated provider before signing in."
        );
    }

    uid = decoded.get("uid") or decoded.get("sub", "");
    display_name = decoded.get("name");
    picture = decoded.get("picture");

    return SSOUserInfo(
        email=str(email),
        external_id=str(uid),
        email_verified=decoded.get('email_verified') is True,
        display_name=str(display_name) if display_name else None,
        picture=str(picture) if picture else None
    );
}
