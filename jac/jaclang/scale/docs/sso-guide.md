
# Single Sign-On (SSO) Guide

Jac Scale comes with a robust Single Sign-On (SSO) system that supports **Google**, **Apple**, and **GitHub** authentication out of the box and is designed to be easily extensible for other providers.

## 1. Configuration

SSO configuration is managed via the `jac.toml` file in your project root.

### Enable SSO

Add the following configuration to your `jac.toml`:

```toml
[serve.auth]
secret = "your_jwt_secret_key"
algorithm = "HS256"
token_ttl_days = 7

[scale.sso]
host = "http://localhost:8000"
client_auth_callback_url = ""  # Optional: frontend URL to redirect after SSO (e.g., "https://myapp.com/auth-done")

# Configure specific providers
[scale.sso.google]
client_id = "${GOOGLE_CLIENT_ID}"
client_secret = "${GOOGLE_CLIENT_SECRET}"

[scale.sso.apple]
client_id = "${APPLE_CLIENT_ID}"
client_secret = "${APPLE_CLIENT_SECRET}"

[scale.sso.github]
client_id = "${GITHUB_CLIENT_ID}"
client_secret = "${GITHUB_CLIENT_SECRET}"
```

Only providers with both `client_id` and `client_secret` configured will be available. Unconfigured providers are silently skipped.

### How an SSO login finds its account

1. The provider account has signed in before: that account is used.
2. Otherwise, the provider reports the email as verified and an existing account holds the same email as a **verified** identity: the provider is linked to that account.
3. Otherwise a new account is created, with the provider-verified email stored as a verified email identity when `[serve.auth.identifiers] email` accepts one.

An unverified provider email is never used to find an account, and a matching local email that is itself unverified fails the login with `SSO_EMAIL_IN_USE` instead of linking. With `[serve.auth.identifiers] email = "required"` a provider that shares no verified email fails with `SSO_EMAIL_REQUIRED`, and with `[serve.auth.registration] enabled = false` SSO signs in existing accounts only. An account with a verified second factor gets the second-factor challenge (`mfa_required`, `challenge_token`) instead of a token, to be completed at `/user/mfa/login`; a frontend redirect carries it as `?mfa_required=1&challenge_token=...`.

## 2. Endpoints

### Initiation

```
GET /sso/{platform}/{operation}
```

- `platform`: `google`, `apple`, or `github`
- `operation`: `login` or `register`

Redirects the user to the SSO provider's authorization page.

### Callback (unified)

```
GET  /sso/{platform}/callback
POST /sso/{platform}/callback
```

A single callback endpoint handles both login and registration:

- If the user **already exists**: logs them in and returns a JWT token.
- If the user **does not exist**: automatically registers them with a random password, then returns a JWT token.

Both GET and POST methods are supported (Apple Sign In uses POST for its callback).

### Frontend Redirect

If `client_auth_callback_url` is configured, the callback redirects to that URL with query parameters:

- **Success**: `{client_auth_callback_url}?token={jwt_token}`
- **Error**: `{client_auth_callback_url}?error={code}&message={details}`

If not configured, the callback returns a JSON `TransportResponse`.

### Connected accounts

Sign-in only asks a provider who the user is. To call its APIs for the user, add the extra permissions the app may request, such as `scopes = ["https://www.googleapis.com/auth/calendar.readonly"]` under `[scale.sso.google]`, and point `client_auth_callback_url` at a page of your app. A signed-in user connects with `await jacSsoConnect("google")`, the callback page finishes with `await jacSsoFinish()`, and server code gets a refreshed access token with `await sso_access_token("google")` from `jaclang.scale.sso.grants`. Tokens are encrypted at rest under `[serve.auth] secret` and never reach the client. The full reference is the "Connected accounts" part of the jac-scale HTTP reference.

## 3. Google SSO Setup

1. Go to the [Google Cloud Console](https://console.cloud.google.com/).
2. Create a new project or select an existing one.
3. Go to **APIs & Services > Credentials**.
4. Click **Create Credentials > OAuth client ID**.
5. Select **Web application**.
6. Add the redirect URI:

   ```
   http://localhost:8000/sso/google/callback
   ```

7. Copy the **Client ID** and **Client Secret**.
8. Export them as environment variables:

   ```bash
   export GOOGLE_CLIENT_ID="your_client_id"
   export GOOGLE_CLIENT_SECRET="your_client_secret"
   ```

## 4. Apple SSO Setup

1. Go to the [Apple Developer Portal](https://developer.apple.com/).
2. Register an **App ID** with **Sign In with Apple** enabled.
3. Create a **Services ID** for web authentication.
4. Configure the redirect URI:

   ```
   http://localhost:8000/sso/apple/callback
   ```

5. Generate a **Client Secret** (Apple uses a JWT-based secret).
6. Export them as environment variables:

   ```bash
   export APPLE_CLIENT_ID="your_services_id"
   export APPLE_CLIENT_SECRET="your_client_secret"
   ```

> **Note**: Apple Sign In sends callbacks as POST requests, which is why both GET and POST callback endpoints are registered.

## 5. GitHub SSO Setup

GitHub sign-in asks for the public identity only. The one exception is `[serve.auth.identifiers] email = "required"`: an account then needs an email, so the `user:email` scope is requested and the account's verified primary address is read. Under any other setting a GitHub account is created or matched by its GitHub ID alone and never linked by email.

1. Go to [GitHub Developer Settings](https://github.com/settings/developers).
2. Click **New OAuth App**.
3. Set the **Authorization callback URL** to:

   ```
   http://localhost:8000/sso/github/callback
   ```

4. Copy the **Client ID** and generate a **Client Secret**.
5. Export them as environment variables:

   ```bash
   export GITHUB_CLIENT_ID="your_client_id"
   export GITHUB_CLIENT_SECRET="your_client_secret"
   ```

## 6. Adding New SSO Providers

OAuth providers extend `OAuth2CodeProvider`, which exchanges the authorization code for tokens; `OAuthSession` runs the redirect and callback around it. To add a new provider (e.g., Microsoft), follow these steps:

### Step 1: Add the Platform to the Enum

In `jac_scale/enums.jac`, add the new platform:

```jac
enum Platforms {
    GOOGLE = 'google',
    APPLE = 'apple',
    GITHUB = 'github',
    MICROSOFT = 'microsoft',
}
```

### Step 2: Create the Provider Class

Create a new file `sso/microsoft.jac` extending `OAuth2CodeProvider` (which handles the redirect, state nonce, and code-for-token exchange; you supply the endpoints and the user fetch):

```jac
import from jaclang.scale.sso.provider { OAuth2CodeProvider, SSOUserInfo }
import from jaclang.server.serving.client { arequest }

obj MicrosoftSSOProvider(OAuth2CodeProvider) {
    def authorize_url -> str {
        return 'https://login.microsoftonline.com/common/oauth2/v2.0/authorize';
    }

    def token_url -> str {
        return 'https://login.microsoftonline.com/common/oauth2/v2.0/token';
    }

    def scope -> str {
        return 'openid email profile User.Read';
    }

    async def fetch_user(
        access_token: str, token_payload: dict[str, any]
    ) -> SSOUserInfo {
        resp = await arequest(
            'GET',
            'https://graph.microsoft.com/v1.0/me',
            headers={'Authorization': f"Bearer {access_token}"}
        );
        if not resp.ok() {
            raise RuntimeError(f"Microsoft Graph /me failed: HTTP {resp.status_code}");
        }
        info = resp.json();
        return SSOUserInfo(
            email=str(info.get('mail') or info.get('userPrincipalName')),
            external_id=str(info.get('id')),
            display_name=info.get('displayName')
        );
    }
}
```

### Step 3: Register in UserManager and Config

1. Add the provider instantiation in `impl/user_manager.impl.jac` inside `get_sso()`:

```jac
if platform == Platforms.MICROSOFT.value {
    import from myapp.sso.microsoft { MicrosoftSSOProvider }
    return MicrosoftSSOProvider(
        client_id=credentials['client_id'],
        client_secret=credentials['client_secret'],
        redirect_uri=redirect_uri,
        allow_insecure_http=True
    );
}
```

1. Add the default config in `impl/config_loader.impl.jac`:

```jac
'microsoft': {'client_id': '', 'client_secret': ''}
```

1. Add the config parsing in `get_sso_config()`.

## 7. UserManager Extension Pattern

Jac Scale replaces the core `UserManager` through its built-in persistence provider.

### How it works

1. **Provider Method**: The core `jac` runtime defines `get_user_manager()`, which delegates to the scale provider when jac-scale is installed.
2. **Implementation**: `jac-scale` provides the override in `plugin.jac`:

    ```jac
    static def get_user_manager(base_path: str) -> UserManager {
        return UserManager(base_path=base_path);
    }
    ```

3. **Custom Logic**: The `UserManager` extends the base `UserManager` to add:
    - JWT-based authentication
    - SSO handling (unified callback with auto-registration)
    - SSO account linking
    - Role-based user management
