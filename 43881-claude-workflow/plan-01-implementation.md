# Implementation Plan — Personal Access Tokens (ticket #43881, our subset)

Status: DRAFT for review. Date: 2026-08-18. No code until user approves.
Scope (locked): multi-token PAT, OAuth-style scopes, admin panel (enable/disable + force-invalidate),
self-service in My account, feature-flagged, full tests. Legacy `api` tokens untouched. Migration-flow
legacy→PAT is OUT OF SCOPE. Notifications: DESIGNED here, implemented later.

Guiding constraints (from CLAUDE.md priorities): isolate, make reversible, don't disturb existing users.
Everything below is gated by `Setting rest_api_pat_enabled` (default 0) AND, transport-wise, by the
`rm_pat_` secret prefix — so with the flag off and no `rm_pat_` tokens in existence, behaviour is byte-for-byte
identical to today.

---

## Phase 0 — Feature flag + settings (smallest, reversible first step)
Files:
- `config/settings.yml`: add
  - `rest_api_pat_enabled: {default: 0}`  (the gate; mirror `rest_api_enabled` at :333)
  - `pat_default_lifetime_days: {default: 30}`
  - `pat_max_lifetime_days: {default: 90}`  (admin cap on expiry; RESOLVED = 90)
- `app/views/settings/_api.html.erb`: add `setting_check_box :rest_api_pat_enabled` + number fields for the two
  lifetime settings (only meaningful when PAT enabled). Follows existing `setting_check_box :rest_api_enabled` pattern.
- `config/locales/en.yml`: labels `setting_rest_api_pat_enabled`, `setting_pat_default_lifetime_days`, etc.
Tests: settings controller test that the new tab fields persist. 
Rollback: delete keys + revert partial. Zero effect while default 0.
Risk: none — pure additive config.

## Phase 1 — Data model: migration + PersonalAccessToken model
### 1a. Migration `db/migrate/<UTC_TS>_create_personal_access_tokens.rb`
- `class CreatePersonalAccessTokens < ActiveRecord::Migration[7.2]` (matches Doorkeeper migration base version).
- Timestamp filename generated at creation time (UTC, `YYYYMMDDHHMMSS`). Redmine recent migrations are timestamped.
- Columns (final, from research-02 §C):
  | column | type | constraints |
  |---|---|---|
  | user_id | integer | null:false, index, FK→users |
  | name | string | null:false |
  | token_hash | string, limit 64 | null:false, **unique index** |
  | scopes | text | null:true at DB; model requires >=1 scope. NOTE: empty scope = ZERO perms (`unscoped & []`), not "all" |
  | expires_on | datetime | null:false |
  | last_used_on | datetime | null:true |
  | last_used_ip | string | null:true |
  | active | boolean | null:false, default:true |
  | revoked_on | datetime | null:true |
  | created_on | datetime | null:false |
  | updated_on | datetime | null:false |
- NO DB FK (DECIDED in impl): mirrors legacy `tokens` (indexed user_id, no FK) so User.delete_all etc. aren't
  blocked; cleanup via User has_many dependent: :delete_all. (Adding a FK broke query_test's User.delete_all.)
- Reversible (`change` method). DONE: migration 20260817230042.
Rollback: `rails db:rollback` drops table cleanly (only User has_many references it).

### 1b. Model `app/models/personal_access_token.rb`
- `# frozen_string_literal: true` + GPL header (every Redmine file has it).
- `class PersonalAccessToken < ApplicationRecord`
- `belongs_to :user`
- `safe_attributes` for user-settable fields (name, scopes, expires_on) — Redmine's mass-assignment guard
  (VERIFY exact pattern against another model at impl time).
- Validations:
  - `validates :name, presence: true`
  - `validates :token_hash, presence: true, uniqueness: true`
  - `validates :expires_on, presence: true`  (mandatory expiry)
  - custom: expires_on not in past, not beyond `Setting.pat_max_lifetime_days`
  - custom `validate_scopes`: each scope ∈ `Redmine::AccessControl.permissions.map{|p| p.name.to_s}` (+ 'admin').
    Reject invalid with clear message. (Our own validator — NOT Doorkeeper's enforce_configured_scopes.)
  - NOTE (impl): curated default list method is `default_scope_names`, NOT `default_scopes` (reserved AR method).
- Secret handling (class + instance):
  - `PREFIX = 'rm_pat_'`
  - `generate!`: build plaintext = `PREFIX + Redmine::Utils.random_hex(N)`; store `token_hash = digest(plaintext)`;
    return plaintext ONCE (never persisted, shown once in UI).
  - `self.digest(plaintext) = Digest::SHA256.hexdigest(plaintext)`
  - `self.authenticate(plaintext)`: return token where token_hash = digest, `active`, not `revoked?`, not `expired?`.
    Indexed lookup on token_hash (no cross-row secure_compare needed — hash is non-reversible).
  - `expired? = expires_on < Time.now`; `revoked? = revoked_on.present?`; `usable? = active && !revoked? && !expired?`
  - `scope_list = scopes.to_s.split` → symbols for oauth_scope assignment.
  - `touch_last_used!(ip)`: THROTTLED — only write if last_used_on nil or older than THROTTLE (e.g. 10.min),
    to avoid a DB write per API request. Update last_used_on + last_used_ip.
  - `revoke!`: set revoked_on = Time.now (permanent). `active` toggled separately by admin/user.
Tests: `test/unit/personal_access_token_test.rb` — creation, digest/authenticate roundtrip, expiry, revoke,
scope validation (valid + invalid), throttled last_used, uniqueness. Fixture `test/fixtures/personal_access_tokens.yml`.
Rollback: delete model + migration. Nothing calls it yet.
Risk: isolated new class; no existing code path touched.

## Phase 2 — Authentication hook (the one existing-code touch; guarded tightly)
File: `app/controllers/application_controller.rb`, `find_current_user` (~line 131, the `api_key_from_request` branch).
Design — PREFIX-ROUTED so legacy path is literally unchanged:
```
if (key = api_key_from_request)
  if Setting.rest_api_pat_enabled? && key.to_s.start_with?(PersonalAccessToken::PREFIX)
    if (pat = PersonalAccessToken.authenticate(key)) && pat.user.active?
      user = pat.user
      user.oauth_scope = pat.scope_list      # reuse existing enforcement pipeline
      pat.touch_last_used!(request.remote_ip)
    end
  else
    user = User.find_by_api_key(key)          # UNCHANGED legacy path
  end
end
```
- Transport coverage: `?key=` param + `X-Redmine-API-Key` header flow through `api_key_from_request`; the HTTP
  Basic **username** path is a SEPARATE branch (application_controller.rb:152, `User.find_by_api_key(username)`).
  RESOLVED (A): PAT works on ALL THREE. Because the caller needs the PAT object (to set oauth_scope + touch
  last_used), the shared routing is best as a controller-private helper, e.g.
  `authenticate_personal_access_token(key)` that: guards flag+prefix, calls `PersonalAccessToken.authenticate(key)`,
  and if usable sets `user.oauth_scope = pat.scope_list` + `pat.touch_last_used!(request.remote_ip)`, returns user or nil.
  Call it from BOTH branches; on nil fall back to legacy `User.find_by_api_key` (only when prefix absent).
  (`PersonalAccessToken.authenticate` returns the token, not a user, so a bare `User.find_by_*` wrapper would drop
  the token handle — keep the side-effects in the shared helper.) Tests must cover param, header, AND Basic.
- `oauth_scope` reuse makes `admin?` require the `admin` scope and intersects role perms — de-privileging for free.
- Empty scopes ⇒ `unscoped & []` = [] ⇒ no permissions. RESOLVED: ≥1 scope required at creation, so a usable
  PAT always carries a non-empty scope list. (Still VERIFY empty-array vs nil `@oauth_scope` behaviour at impl —
  nil = full perms, [] = none; PAT must pass an array, never nil.)
Tests: integration test `test/integration/api_test/personal_access_tokens_test.rb` (or extend existing api auth
tests) — valid PAT authorizes within scope, out-of-scope denied, expired/revoked/inactive rejected 401,
flag-off ⇒ PAT rejected, legacy api key still works unchanged, admin scope gate.
Rollback: revert the one branch; prefix-routing means removal restores exact prior behaviour.
Risk: MEDIUM (touches auth). Mitigations: flag gate + prefix gate + legacy branch byte-unchanged + tests
asserting legacy path intact.

## Phase 3 — Self-service UI (My account)
Files:
- `config/routes.rb`: RESTful `resources :personal_access_tokens` under a `my/` scope (e.g.
  `my/personal_access_tokens` → new controller). Keep existing `my/api_key` routes untouched.
- `app/controllers/my/personal_access_tokens_controller.rb` = `My::PersonalAccessTokensController` (DECIDED
  naming; admin counterpart = `Admin::PersonalAccessTokensController` in Phase 4; shared scope partial in a
  neutral path). `before_action :require_login`; wrap create/revoke in
  `require_sudo_mode` (matches how reset_api_key is guarded, my_controller.rb:29).
  Guard whole controller with `before_action` returning 404 unless `Setting.rest_api_pat_enabled?`.
  Actions: index (list own), new/create (show plaintext ONCE), update (toggle active / rename), destroy or revoke.
- Views under `app/views/my/personal_access_tokens/` + a section in `app/views/my/_sidebar.html.erb`
  (guarded `if Setting.rest_api_enabled? && Setting.rest_api_pat_enabled?`), next to the existing API key block.
- Scope picker partial (Phase 5).
Tests: functional test for the controller (create/list/toggle/revoke, sudo enforced, flag-off ⇒ 404, user can't
see others' tokens).
Rollback: remove controller/views/routes; sidebar block is flag-guarded.
Risk: LOW — additive; legacy api_key UI untouched.

## Phase 4 — Admin panel (all users' tokens)
Files:
- `lib/redmine/preparation.rb` admin_menu: add
  `menu.push :personal_access_tokens, {controller: 'admin/personal_access_tokens'}, :if => Proc.new {
   Setting.rest_api_enabled? && Setting.rest_api_pat_enabled? }, ...` — mirrors the `:applications` OAuth item
  (preparation.rb:283) which is itself `:if rest_api_enabled?`.
- `app/controllers/admin/personal_access_tokens_controller.rb`: `before_action :require_admin`. Actions:
  index (all tokens, filter by user/status), update (toggle `active` — the reversible on/off),
  revoke (set revoked_on — permanent force-invalidate). Read + govern; not create (users create their own).
- Views `app/views/admin/personal_access_tokens/index.html.erb` — table with user, name, scopes, expires_on,
  last_used_on/ip, active toggle, revoke button. Use Redmine list/table conventions.
Tests: functional test — require_admin enforced, toggle active, revoke sets revoked_on, non-admin blocked,
flag-off ⇒ menu hidden + controller 404.
Rollback: remove menu item + controller/views.
Risk: LOW — additive, admin-only, flag-gated.

## Phase 5 — Scope-selection UI (minimal, required)
- No reusable partial exists (OAuth uses Doorkeeper's own views). Build minimal picker following the ROLES
  permission-grouping pattern (`Redmine::AccessControl.permissions` grouped by `project_module`, as the roles
  permissions report does). Checkboxes of permission names → joined into `scopes`.
- Partial `app/views/personal_access_tokens/_scopes.html.erb` shared by My-account new/edit form.
- Keep v1 minimal: module-grouped checkbox list + an `admin` scope checkbox. New-token form preselects the
  curated view-only default set (PersonalAccessToken::DEFAULT_SCOPES). No per-project scoping (RESOLVED: OUT for v1).
Tests: covered via controller create test asserting selected scopes persist and invalid rejected.
Risk: LOW.

## Phase 6 — i18n + polish
- All labels/buttons/flash/mail strings in `config/locales/en.yml` (other locales fall back to en; add if trivial).
- Ensure strings: token created (show once), copy button, expiry warnings, revoke confirm, admin table headers.

## Deferred design (documented, NOT built now)
### Expiry notifications (30/7/1 days)
- `Mailer.token_expiration_warning(user, token, days_left)` + `self.deliver_...` (pattern: mailer.rb:511).
- Rake task `lib/tasks/pat.rake` → `redmine:send_token_expiration_reminders` (pattern: reminder.rake →
  `redmine:send_reminders`). Selects tokens with expires_on in {30,7,1} day windows, not revoked, active.
- NO built-in scheduler in Redmine → admin runs via external cron (same as existing reminders). Document this.
- Idempotency: to avoid re-sending, either track last-notified threshold on the token (extra column, future
  migration) or rely on exact-day window in the cron. Decide when implementing.

## OUT OF SCOPE (ticket pillars we are NOT doing)
Rate limiting (pillar 3), structured audit logging (4), granular endpoint on/off (5), CORS (6),
legacy→PAT migration/deprecation flow, per-project token scoping.

## Open items — RESOLVED 2026-08-18
1. Empty-scopes: REQUIRE ≥1 scope at creation. Default preselection = CURATED VIEW-ONLY set (true view_*
   perms), EXCLUDING close_project/delete_project (they carry :read=>true, so the read? flag is unsafe as a
   default). Needs a curated constant of default scope permission names (define at impl, e.g.
   PersonalAccessToken::DEFAULT_SCOPES).
2. `pat_max_lifetime_days` = 90.
3. Per-project scoping: OUT for v1 (global permission scopes only).
4. My-account: user can REVOKE own token only (no hard delete). Admin: toggle active + revoke.

## Suggested build order (each phase independently shippable & revertable)
0 → 1 → 2 → 3 → 5 → 4 → 6. (Flag+settings, then model, then auth, then self-service, then scope UI it needs,
then admin, then i18n polish.) Tests written within each phase, run locally by me (not delegated).
