# Research 02 — Design inputs for PAT + scopes + admin panel

Date: 2026-08-17. Scope locked by user: multi-token PAT, OAuth-style scopes, admin panel (enable/disable + force-invalidate), full tests. Leaning new table.

## A. Column naming convention (VERIFIED against all migrations — 2026-08-17)
- The rumored rule "`_on` = date, `_at` = datetime" is FALSE in this codebase. Evidence:
  - `_on` columns are DATETIMEs: created_on/updated_on (datetime/timestamp), `last_login_on` (datetime), `committed_on` (datetime). Only `spent_on` is `:date`.
  - True date fields use `_date`: `due_date`, `start_date`.
  - The ONLY `_at` column in the whole schema is `users.twofa_totp_last_used_at`, typed `:integer` (unix ts), not datetime.
- **CONCLUSION: Redmine convention = `_on` for datetime columns.** Closest precedent for our fields: `last_login_on` (datetime).
- **DECISION:** use `expires_on`, `last_used_on`, `created_on`, `updated_on`. For revocation, native style = `revoked_on` (Doorkeeper's `revoked_at` is the gem's convention). PENDING user confirm on revoked_on vs revoked_at.

## B. New table vs extend `tokens` → NEW TABLE
Three independent arguments (all confirmed against code):
1. `tokens.value` is `string(40)`; SHA256 hex = 64 → cannot reuse column.
2. `Token` action `api` is `max_instances:1` + `has_one :api_token` — "multiple named tokens" breaks the model's core assumption.
3. Isolation/rollback: `tokens` serves 7 security-sensitive actions (session, autologin, 2FA backup...). Adding nullable columns + relaxing max_instances risks all of them.
- **Closest in-repo analog = `oauth_access_tokens`** (Doorkeeper migration): separate table, hashed `token`, `scopes` text, `expires_in`, `revoked_at`, `resource_owner_id`, unique index on token. Mirror this shape.

## C. `personal_access_tokens` columns (user-approved 2026-08-17, 2 names pending)
| column | type | notes |
|---|---|---|
| id | pk | implicit |
| user_id | integer, not null, indexed, FK | owner |
| name | string, not null | user label. Redmine uses `name` not `title` (user agreed table design) |
| token_hash | string(64), not null, unique index | SHA256 hex of secret. NOT named `hash` — `hash` overrides Ruby Object#hash (footgun). PENDING user confirm of `token_hash`. |
| scopes | text | permission names joined (Doorkeeper stores scopes as text) |
| expires_on | datetime, not null | mandatory expiry (default now+30d via Setting) |
| last_used_on | datetime, nullable | abandoned-token detection (throttled writes) |
| last_used_ip | string, nullable | user approved |
| active | boolean, not null, default true | reversible on/off toggle (admin + user) |
| revoked_on | datetime, nullable | permanent force-invalidate. `revoked?` = present?. User asked for `revoked_at` + `revoked` boolean; RECOMMEND single `revoked_on` + method to avoid 2 sources of truth. PENDING user decision. |
| created_on | datetime, not null | Redmine convention |
| updated_on | datetime, not null | Redmine convention |

TWO OPEN NAMING/DESIGN ITEMS pending user: (1) `token_hash` vs other; (2) `revoked_on` only vs `revoked_at`+`revoked` boolean.

## D. Scope mechanism reuse (verified — big win)
- Vocabulary: `Redmine::AccessControl.permissions.map(&:name)` (+ `:admin`), same source Doorkeeper uses (30-redmine.rb:51-52).
- Enforcement pipeline ALREADY exists and is generic:
  - `User#allowed_to?` → `Role#allowed_to?(action, @oauth_scope)` (user.rb:770,789)
  - `Role#allowed_permissions` intersects: `unscoped & scope` (role.rb:304-311)
  - `User#admin?` gated by `@oauth_scope.include?(:admin)` (user.rb:737)
  - `authorized_by_oauth?` = `!@oauth_scope.nil?` (user.rb:747)
- **Reuse plan:** on PAT auth, set `user.oauth_scope = pat.scope_list`. Everything downstream de-privileges automatically.
- **Naming caveat (RESOLVED):** `oauth_scope` is `attr_writer :oauth_scope` (user.rb:115) — an IN-MEMORY, request-scoped attribute, NOT a DB column (verified: absent from all db/migrate). Set per-request in application_controller.rb:138. DECISION: reuse as-is now. Optional future rename to `token_scope` is a PURE CODE refactor (rename attr_writer + 4 `@oauth_scope` reads + `authorized_by_oauth?` + 1 controller setter) — NO migration/backfill/deprecation window needed (earlier multi-release plan was based on the false premise that it's a column).

## D2. Feature flag (DECIDED 2026-08-17)
- Redmine has NO formal feature-flag framework (grep: no "feature flag" terminology). Two mechanisms:
  - `Setting` (config/settings.yml + DB): runtime admin-UI toggle, no restart. Precedent: `rest_api_enabled: default:0`, `twofa`, `jsonp_enabled`.
  - `Redmine::Configuration` (config/configuration.yml): deploy-level, restart-required, not in admin UI. For infra (storage paths, cookie names).
- **DECISION: `Setting rest_api_pat_enabled`, default 0 (off).** Idiomatic, matches rest_api_enabled, live-toggle, easy rollback. PAT reachable only when rest_api_enabled already on → natural child toggle under Administration > Settings > API.
- Validation reuse: can validate PAT scopes against `Redmine::AccessControl.permissions` ourselves, or use `Doorkeeper::OAuth::Scopes` parser. Doorkeeper's `enforce_configured_scopes` is an app-level config for OAuth apps, not directly a reusable validator for PATs.

## E. Scope-selection UI — NO direct reuse available
- OAuth app management uses **Doorkeeper's built-in views** (no Redmine override): `Doorkeeper::ApplicationsController.layout "admin"` (30-redmine.rb:84). There is NO Redmine scope-checkbox partial.
- Reusable *pattern* instead: the **Roles permissions UI** groups `Redmine::AccessControl.permissions` by module (`app/views/roles/`, permission report). A scope picker should follow that grouping. This is build-new, borrowing the roles layout idea.

## F. Settings / defaults (verified)
- Defaults in `config/settings.yml`; runtime-editable via `Setting` model (DB-backed, no restart). rest_api_enabled at settings.yml:333.
- New keys likely: `pat_max_lifetime_days` (admin cap), `pat_default_lifetime_days` (DECIDED default = 30). Mandatory-expiry enforced in model validation using these.

## G. Token format / prefix
- Current API tokens have **NO prefix** — `Redmine::Utils.random_hex(20)` = 40 hex chars.
- DECIDED prefix: **`rm_pat_`** (e.g. `rm_pat_<random_hex>`). Benefits: secret-scanning, log identification, cheap type discrimination before DB hit.
- With hashing: store SHA256 of the full secret; prefix is part of the hashed string but also identifiable in plaintext at creation. Consider storing a short display suffix for the UI ("...ab12").

## H. Notifications (verified system exists)
- Mailer: `app/models/mailer.rb` — `security_notification` / `self.deliver_security_notification` (mailer.rb:483,511), pattern `xxx(...).deliver_later`.
- Scheduling: Redmine has NO built-in scheduler; reminders run via **external cron** calling a rake task — model: `lib/tasks/reminder.rake` → `rake redmine:send_reminders`.
- **Plan for 30/7/1-day expiry warnings:** new `Mailer.token_expiration_warning` + rake task `redmine:send_token_expiration_reminders`, documented to be cron-driven (same UX as existing reminders). Flag: no scheduler means admin must configure cron.

## I. Last-used tracking — write-amplification caveat
- Updating `last_used_on` on every API call = 1 write per request. Mitigation: throttle (only update if older than N minutes), common Rails pattern. Doorkeeper doesn't track last_used by default. Decide throttle window.

## J. Hashed lookup mechanism
- Legacy `Token.find_token` fetches by plaintext value then `secure_compare`.
- PAT: compute `SHA256(presented_secret)`, look up by unique-indexed `value` (hash). Direct indexed lookup; no cross-row secure_compare needed (hash is non-reversible, not timing-sensitive). Same approach Doorkeeper uses for hashed tokens.
