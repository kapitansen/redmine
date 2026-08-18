# Research 01 — Existing token/API-auth mechanism (as of branch feature/43881-personal-access-tokens)

Date: 2026-08-17. All references are real files in this repo.

## Environment / versions
- Ruby: Gemfile requires `>= 3.2.0, < 3.5.0` (Gemfile:3). NOTE: local shell `ruby -v` = 2.6.10 (system default) — a version manager must supply 3.2+. **Unverified how the app is actually booted locally.**
- Rails: `7.2.3` (Gemfile:5).
- Test framework: minitest `~> 5.27` (Gemfile:126). Tests in `test/unit`, `test/functional`, `test/integration`.
- Static analysis: RuboCop present — `.rubocop.yml` + large `.rubocop_todo.yml`. `rubocop-rails ~> 2.32` in Gemfile.
- No `db/schema.rb`. Migrations are the source of truth (`db/migrate/*`).
- OAuth2 provider already present: `doorkeeper ~> 5.8.2` (Gemfile), tables added in `db/migrate/20250611092155_create_doorkeeper_tables.rb` (Redmine 6.1).

## The `tokens` table (current data model)
Original columns — `db/migrate/001_setup.rb:191`:
```
user_id  integer  not null default 0
action   string(30) not null
value    string(40) not null      # <-- 40 chars
created_on datetime not null
```
Later migrations: add index on user_id (2009); UNIQUE index on value `tokens_value` (2013); add `updated_on` (2015).

**Constraint flag:** `value` is `string(40)`. Current values are `Redmine::Utils.random_hex(20)` = 40 hex chars (Token#generate_token_value, app/models/token.rb). SHA256 hex = 64 chars → the ticket's "hashed storage" cannot reuse this column as-is; needs a widened column or a new table.

## Token model — app/models/token.rb
- Single table, multiple `action` types registered via `add_action`:
  `api (max 1, no expiry)`, `autologin`, `feeds`, `recovery`, `register`, `session`, `twofa_backup_code`.
- `api` token: `max_instances: 1, validity_time: nil` → **exactly one, never expires** per user.
- `before_create :delete_previous_tokens` enforces max_instances by deleting oldest.
- Lookup: `Token.find_token(action, key)` uses `ActiveSupport::SecurityUtils.secure_compare` — but compares against **plaintext `value` stored in DB** (keys are NOT hashed today).
- `find_token` rejects keys not matching `/\A[a-z0-9]+\z/i` (hex only).

## User model — app/models/user.rb
- `has_one :api_token, -> { where "action='api'" }, class_name: 'Token'` (user.rb:102).
- `def api_key` (user.rb:443): lazily creates the single api token, returns its `value`.
- `User.find_by_api_key(key)` → `Token.find_active_user('api', key)` (user.rb:553).

## Request authentication — app/controllers/application_controller.rb
- `find_current_user` (line 112). For API requests (`api_request?` = format xml/json, line 723), when `Setting.rest_api_enabled?` and `accept_api_auth?`, tries in order:
  1. `api_key_from_request` → `params[:key]` OR header `X-Redmine-API-Key` (line 728).
  2. Doorkeeper OAuth access token (`Doorkeeper.authenticate`) — sets `user.oauth_scope` from `access_token.scopes`.
  3. HTTP Basic: username/password (blocked if 2FA active) OR api key as username.
- Admin impersonation via `X-Redmine-Switch-User` header.
- **2FA bypass the ticket cites:** api key path (1) and OAuth path (2) never check 2FA; only the HTTP Basic username/password path blocks when `twofa_active?`.

## "My account" UI — self-service surface
- `MyController#show_api_key` / `#reset_api_key` (my_controller.rb:134,139), guarded by `require_sudo_mode` (my_controller.rb:29) — sudo mode = recent re-auth requirement.
- Routes: `get/post my/api_key` (routes.rb:97-98). Views: `app/views/my/show_api_key.*`, `_sidebar.html.erb`.
- There is currently **no admin panel for tokens** (admin manages users, settings, etc., not tokens).

## Settings mechanism
- `config/settings.yml` defines defaults (e.g. `rest_api_enabled:` line 333, `twofa:` line 40). Backed by `app/models/setting.rb` (DB-backed, editable at runtime without restart).
- Ticket's proposed `rest_api_rate_limit` / admin max-lifetime would be new Setting keys here.

## OAuth scopes (reusable for "scoped permissions" pillar)
- Doorkeeper tables store `scopes` (text) on applications, grants, tokens.
- `access_token.scopes` already mapped into `user.oauth_scope` in find_current_user — a precedent for scoping.

## Ticket #43881 scope (redmine.org) — 6 pillars, PAT is pillar 1
1. **Personal Access Tokens (hybrid mgmt)** — multiple named tokens/user, mandatory expiry, SHA256-hashed storage (Doorkeeper style), last-used tracking, user + admin UI, legacy-key backward compat. ← primary target.
2. Scoped permissions (reuse OAuth2 scopes; optional per-project).
3. Rate limiting (429; setting `rest_api_rate_limit`; maintainer suggests Rails 7.2 `rate_limit` API).
4. Structured API audit logging.
5. Granular endpoint enable/disable.
6. CORS config.
Proposer + maintainers frame it as phased; PAT first. Complements (not replaces) OAuth2.

## Open questions to resolve with user
- Which pillars are in *our* scope? (ticket says "part of the task" = PAT.)
- New `tokens` columns vs. new dedicated table (`personal_access_tokens`)?
- Backward-compat: keep legacy single `api` token working alongside PATs?
- Reuse OAuth scopes or defer scoping to a later phase?
