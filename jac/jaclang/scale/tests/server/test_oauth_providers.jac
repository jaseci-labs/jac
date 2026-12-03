import asyncio;
import json as json_lib;
import unittest.mock;

"""Stand in for a JSON response from a provider's token or userinfo endpoint."""
obj _OAuthResp {
    has payload: dict[str, any],
        status_code: int = 200;

    def json -> any {
        return self.payload;
    }

    def ok -> bool {
        return 200 <= self.status_code < 400;
    }

    def text -> str {
        return json_lib.dumps(self.payload);
    }
}

"""Serve canned JSON per request, in call order."""
def _oauth_responder(payloads: list[any]) -> any {
    seen: dict[str, any] = {"n": 0};

    async def _fake_arequest(method: str, url: str, **kwargs: any) -> _OAuthResp {
        i = seen["n"];
        seen["n"] = i + 1;
        return _OAuthResp(payload=payloads[min(i, len(payloads) - 1)]);
    }
    return _fake_arequest;
}

"""Exchange a code and fetch its user, as OAuthSession.exchange does."""
async def _exchange_and_fetch(provider: any, code: str = "auth-code-123") -> any {
    payload = await provider._exchange_code(code);
    return await provider.fetch_user(str(payload.get("access_token") or ""), payload);
}


test "each provider's sign-in URL names its authorize endpoint and parameters" {
    for (label, provider, endpoint, present, absent) in [
        (
            "google",
            GoogleSSOProvider(
                client_id="id", client_secret="secret", redirect_uri="https://app/cb"
            ),
            "https://accounts.google.com/o/oauth2/v2/auth",
            ["scope=openid"],
            []
        ),
        (
            "apple",
            AppleSSOProvider(
                client_id="id", client_secret="secret", redirect_uri="https://app/cb"
            ),
            "https://appleid.apple.com/auth/authorize",
            ["response_mode=form_post"],
            []
        ),
        (
            "github",
            GithubSSOProvider(
                client_id="id", client_secret="secret", redirect_uri="https://app/cb"
            ),
            "https://github.com/login/oauth/authorize",
            [],
            ["scope="]
        )
    ] {
        with unittest.mock.patch.object(
            AuthTokenStore, "instance", return_value=FakeTokens()
        ) {
            session = OAuthSession(
                users=fake_users(), provider=provider, platform=label
            );
            start = session.begin(challenge_of("a" * 64));
        }
        assert start.ok , label;
        assert start.url.startswith(endpoint + "?") , label;
        always = ["client_id=id", "response_type=code", f"state={start.state}"];
        for expected in always + present {
            assert expected in start.url , f"{label}: {expected}";
        }
        for unexpected in absent {
            assert unexpected not in start.url , f"{label}: {unexpected}";
        }
    }
}

test "google sso provider exchanges a code and fetches the user" {
    provider = GoogleSSOProvider(
        client_id="id", client_secret="secret", redirect_uri="https://app/cb"
    );
    responder = _oauth_responder(
        [
            {"access_token": "tok-abc"},
            {
                "sub": "12345",
                "email": "test@example.com",
                "name": "Test User",
                "given_name": "Test",
                "family_name": "User"
            }
        ]
    );
    with unittest.mock.patch("jaclang.scale.sso.provider.arequest", responder), unittest.mock.patch(
        "jaclang.scale.sso.google.arequest", responder
    ) {
        result: any = asyncio.run(_exchange_and_fetch(provider));
    }
    assert result.email == "test@example.com";
    assert result.external_id == "12345";
    assert result.display_name == "Test User";
}

test "apple sso provider exchanges a code and reads the user from its id_token" {
    import from jaclang.server.serving.authcrypt { jwt_encode }
    provider = AppleSSOProvider(
        client_id="id", client_secret="secret", redirect_uri="https://app/cb"
    );
    # Apple carries identity in the id_token rather than a userinfo endpoint.
    id_token = jwt_encode(
        {"sub": "apple_12345", "email": "test@privaterelay.appleid.com"}, "unused"
    );
    responder = _oauth_responder([{"access_token": "tok", "id_token": id_token}]);
    with unittest.mock.patch("jaclang.scale.sso.provider.arequest", responder) {
        result: any = asyncio.run(_exchange_and_fetch(provider));
    }
    assert result.email == "test@privaterelay.appleid.com";
    assert result.external_id == "apple_12345";
}
