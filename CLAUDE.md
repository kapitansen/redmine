We are in the Redmine repository. We need to complete part of the task from this ticket: https://www.redmine.org/issues/43881

We will proceed sequentially, starting with exploring the repository, drawing up a plan, discussing options, and implementing the solution step by step. I have already created a feature branch and a folder called 43881-claude-workflow, where we will store temporary files and files with instructions and research results.
Use this folder as a repository for all working files. 

I also created the CLAUDE.md file (which you are now reading); write the instructions and top‑level information in it. Keep track of its content and the relevance of the data in it.

PRIORITIES: 
- If the codebase doesn't tell you something, say so instead of guessing. I'd rather you fail loudly than build on an assumption.
- safe integration into the existing repository and accepted standards. always ask yourself “how compatible is this, how secure is this, can this be isolated and/or rolled back, how can this be implemented carefully without disturbing existing users.” apply this rule to my suggestions and questions as well.
- a clear plan and documentation of knowledge and decisions made so that we can continue from where we left off.
- always check the agents’ output — they may malfunction or freeze.
- If you’re not sure about the result of the agent’s work, do the job yourself.
- Always do the coding, testing, and final review yourself; don’t delegate these tasks to agents.


# 1. Repository info

- Rails 7.2.3, Ruby >= 3.2 (< 3.5). Test: minitest 5.x (test/unit, test/functional, test/integration).
- Static analysis: RuboCop (.rubocop.yml + .rubocop_todo.yml, rubocop-rails).
- NO db/schema.rb — ordered db/migrate/* IS the schema. Migrations are Ruby classes (ActiveRecord::Migration[7.2]).
- Settings: defaults in config/settings.yml, runtime-editable via Setting model (DB-backed, no restart).
  Separately, Redmine::Configuration (config/configuration.yml) = deploy-level, restart-required, not in admin UI.
- Column convention: `_on` = datetime (created_on/updated_on/last_login_on). `_at` effectively unused. `_date` = date.
- OAuth2 provider exists since 6.1 (doorkeeper 5.8.2). Scope vocabulary = Redmine::AccessControl permission names + :admin
  (config/initializers/30-redmine.rb:51-56). Scope enforcement pipeline (reused by PAT): User#allowed_to? →
  Role#allowed_permissions intersection (`unscoped & scope`, role.rb:304) + User#admin? gated by @oauth_scope (user.rb:737).
- Existing API auth: single Token (action='api', max_instances:1, never expires), stored PLAINTEXT in tokens.value
  string(40). See app/models/token.rb, User#api_key (user.rb:443), ApplicationController#find_current_user (line 112).
- Admin menu registered in lib/redmine/preparation.rb (MenuManager.map :admin_menu). OAuth apps item at :283.
- Full research: 43881-claude-workflow/research-01-existing-auth.md and research-02-pat-design-inputs.md.

# 2. Task scope (LOCKED)

Our subset of ticket #43881 (6 pillars total; we do part):
- Personal Access Tokens: MULTIPLE named tokens per user, SHA256-hashed storage, mandatory expiry, last-used tracking.
- Token SCOPES modeled on OAuth (reuse Redmine::AccessControl permissions + the existing @oauth_scope pipeline).
- ADMIN panel for token management: enable/disable (on-off) + force-invalidation, across all users.
- Self-service management in "My account".
- Backward compatibility with the legacy single api token (kept working, untouched).
- Full TESTS for everything (model, controller, integration).
DEFERRED (not our scope): rate limiting, structured audit logging, granular endpoint on/off, CORS,
per-project token scoping, and any legacy→PAT migration/deprecation flow.

# 3. Decisions LOCKED (single source of truth)

Data model — new dedicated table `personal_access_tokens` (NOT extending `tokens`; mirror oauth_access_tokens shape):
- Columns: user_id, name, token_hash, scopes(text), expires_on, last_used_on, last_used_ip,
  active(bool, reversible toggle), revoked_on(nullable, permanent kill), created_on, updated_on.
- `token_hash` NOT `hash` (a `hash` column overrides Ruby Object#hash — footgun). Stores SHA256 hex(64), unique index.
- FOOTGUN #2 (found in Phase 1): the model's class method for the curated default scope list is `default_scope_names`,
  NOT `default_scopes` — `default_scopes` is a reserved ActiveRecord class method (holds default_scope procs);
  overriding it breaks every instantiation.
- NO DB foreign key on personal_access_tokens.user_id (found in Phase 1): mirrors the legacy `tokens` table
  (indexed user_id, no FK) so bulk ops like User.delete_all aren't blocked. Cleanup via
  User `has_many :personal_access_tokens, dependent: :delete_all` (user.rb ~104).
- `revoked_on` only + `revoked?` method (NO separate `revoked` boolean — avoid two sources of truth).

Secret + auth:
- Token format: prefix `rm_pat_` + random hex. Stored hashed (SHA256). Shown plaintext ONCE at creation.
- Auth hook in ApplicationController#find_current_user: PREFIX-ROUTED. If flag on AND key starts with `rm_pat_`
  → PAT.authenticate; ELSE the legacy `User.find_by_api_key` branch stays byte-unchanged.
- RESOLVED (A): PAT MUST also authenticate via HTTP Basic username (curl -u rm_pat_xxx:). Add shared
  `User.find_by_personal_access_token(key)` and route the `rm_pat_` prefix from BOTH the api_key_from_request
  branch AND the HTTP Basic-username branch (app_controller.rb:152). It replaces the 2FA-bypassing
  api-key-as-username, so it lives in the same place.
- Enforcement: set `user.oauth_scope = pat.scope_list` → reuses existing allowed_to? intersection + admin? gate.
  `oauth_scope` is IN-MEMORY (attr_writer user.rb:115), NOT a column; reuse as-is. Optional future rename to
  `token_scope` = pure code refactor (no migration) — deferred, non-blocking.
- last_used_on: THROTTLED writes (e.g. only if older than ~10 min) to avoid per-request write amplification.

Scopes:
- Vocabulary = individual Redmine::AccessControl permission names (+ `admin`), same source OAuth uses.
- Validate at create/update against that list (reject invalid, clear error). Our OWN validator — do NOT use
  Doorkeeper's `enforce_configured_scopes` (that's for OAuth apps).
- ≥1 scope REQUIRED (empty scope = zero perms via `unscoped & []`, so no useless empty tokens).
- Default preselection = CURATED VIEW-ONLY set (true view_* perms), explicitly EXCLUDING close_project /
  delete_project — because the `read?` flag surprisingly marks those two `:read => true` (preparation.rb:40-41).
- Scope-selection UI: build minimal, module-grouped checkbox picker (follow Roles permission-grouping; no
  reusable partial exists). Per-project scoping OUT for v1.

Settings / flag (config/settings.yml + Setting model, runtime-editable):
- `rest_api_pat_enabled` default 0 (the feature gate; NOT configuration.yml). Whole PAT surface gated on it.
- `pat_default_lifetime_days` = 30. `pat_max_lifetime_days` = 90 (hard cap on expiry).

Admin panel vs self-service:
- User (My account): create, list own, rename, toggle active, REVOKE own token. NO hard delete for users.
- Admin panel: view ALL users' tokens, toggle `active`, REVOKE (set revoked_on). Menu item mirrors OAuth
  `:applications` entry (preparation.rb:283), gated on rest_api_enabled? && rest_api_pat_enabled?.

Deferred (designed in plan, built later): expiry notifications 30/7/1 days (Mailer + cron rake like
redmine:send_reminders; Redmine has no built-in scheduler).

# 4. Research status

DONE (see research-01-existing-auth.md, research-02-pat-design-inputs.md): existing API auth + data model;
token naming / no-admin-panel-today; settings + constants storage; data model + migration conventions;
feature-flag mechanism (Setting-based, no formal framework); versions/deps; static analysis (RuboCop);
test system structure (minitest + fixtures); external docs (redmine.org — reference only, not copied).

Local run/test: RESOLVED & WORKING (see research-03-local-env.md). rbenv + Ruby 3.3.12 (NOT set global; system
ruby stays 2.6), gems bundled, sqlite dev/test DB, config/database.yml (gitignored). Smoke test token_test.rb
PASSED (14 runs, 0 failures). Test command (prefix every call — shell state doesn't persist):
  cd .../redmine; export RBENV_VERSION=3.3.12 PATH="$HOME/.rbenv/shims:$PATH"
  RAILS_ENV=test bundle exec rails test <path>
After adding a migration: RAILS_ENV=test bundle exec rake db:migrate before running tests.

REMAINING / open research:
- Compliance (SOC 2 / ISO 27001): not derivable from the codebase (org-level, no artifacts in repo). Treat as
  N/A to the code; design already follows security best practice (hashing, expiry, scoping, least privilege).

# 5. Roadmap

1. [done] .gitignore the workflow folder + CLAUDE.md.
2. [done] Clarify + lock task scope (section 2).
3. [done] Research codebase; save results (research-01, research-02).
4. [done] Write implementation plan → plan-01-implementation.md (7 phases, build order 0→1→2→3→5→4→6).
5. [done] Lock all design decisions (section 3).
6. [done] Local run/test environment working (rbenv Ruby 3.3.12 + sqlite; smoke test passed).
7. [done] Phase 0 — feature flag + settings. Files: config/settings.yml (rest_api_pat_enabled=0,
   pat_default_lifetime_days=30, pat_max_lifetime_days=90), app/views/settings/_api.html.erb (checkbox + 2 int
   fields), config/locales/en.yml (3 setting_* labels), test/functional/settings_controller_test.rb (2 tests).
   Tests GREEN (settings suite 22 runs, 0 failures); RuboCop clean. No existing behaviour changed.
8. [done] Phase 1 — migration (db/migrate/20260817230042_create_personal_access_tokens.rb, no FK) +
   PersonalAccessToken model + User has_many + fixture (test/fixtures/personal_access_tokens.yml) +
   unit test (test/unit/personal_access_token_test.rb, 25 tests). Full unit suite GREEN (2657 runs, 0 failures,
   0 errors); RuboCop clean. Model API: generate_token/plain_token, digest, authenticate, usable?/expired?/
   revoked?, revoke!, touch_last_used! (throttled 10m), scope_list, available_scopes, default_scope_names,
   default_expiration.
9. [done] Phase 2 — auth hook. ApplicationController#find_current_user: both the api_key_from_request branch
   and the HTTP Basic-username branch now call private helper find_user_by_personal_access_token(key)
   (flag+prefix guard → PersonalAccessToken.authenticate → user.active? → set oauth_scope + touch_last_used),
   falling back to legacy User.find_by_api_key. Integration test test/integration/api_test/
   personal_access_tokens_test.rb (15 tests: 3 transports, flag-off, expired/revoked/inactive/locked, unknown,
   legacy regression, scope allow/deny, admin-scope gate, last-used). Full api_test dir GREEN (372 runs, 0
   failures); RuboCop clean. Legacy path byte-unchanged.
10. [done] Phase 3 — self-service UI + Phase 5 scope picker (folded in). Files: config/routes.rb (resources
    :personal_access_tokens under my/, only index/create + member revoke/toggle); app/controllers/my/
    personal_access_tokens_controller.rb (My::PersonalAccessTokensController, require_login + flag-404 + sudo;
    index/create/revoke/toggle; plaintext shown once via render, never stored); views my/personal_access_tokens/
    index.html.erb + _scopes.html.erb (module-grouped checkbox picker, view-only defaults preselected, admin
    scope); my/_sidebar.html.erb link (flag-guarded); en.yml labels; test/functional/my/
    personal_access_tokens_controller_test.rb (10 tests). Full functional suite GREEN (1971 runs, 0 failures);
    routing GREEN (75); RuboCop clean.
11. [done] Phase 4 — admin panel. Files: config/routes.rb (admin resources, :as admin_personal_access_tokens,
    index + member revoke/toggle); app/controllers/admin/personal_access_tokens_controller.rb (require_admin +
    flag-404 + sudo; index paginated across all users, filter by user_id; revoke/toggle); app/views/admin/
    personal_access_tokens/index.html.erb; lib/redmine/preparation.rb admin_menu item (icon 'key', gated
    rest_api_enabled? && rest_api_pat_enabled?); test/functional/admin/personal_access_tokens_controller_test.rb
    (8 tests incl. menu visibility). Full functional suite GREEN (1979 runs, 0 failures); routing/layout GREEN.
    RuboCop clean.
12. [done] Live browser walkthrough (dev server, sqlite). Verified end-to-end, NO issues found:
    - API settings tab shows the 3 new fields; enabling REST+PAT reveals the admin menu item (key icon).
    - My-account create form: scopes grouped by module, view-only defaults preselected, close/delete_project
      correctly UNchecked. Created token shows the rm_pat_ secret once ("shown only once" banner).
    - Live API: token authenticates via param, header, AND HTTP Basic username; /users/current shows admin:false
      (de-privileged, no admin scope); /users.json (admin) -> 403; wrong token -> 401.
    - last_used_on + IP populated after use; admin panel lists cross-user; admin Disable -> token 401 in real time.
13. [done] Phase 6 — i18n polish. Friendly validation messages via custom symbols under
    activerecord.errors.messages (pat_expiration_in_past / pat_expiration_too_far{count} /
    pat_scopes_empty / pat_scopes_unknown{scopes}); model validate_expires_on/validate_scopes updated;
    unit tests assert exact full_messages. Full unit suite GREEN (2657 runs, 0 failures); i18n_test GREEN
    (3x + in-suite); RuboCop clean. NOTE: saw ONE non-reproducing i18n_test run report 9 failures / 743
    assertions (vs stable 800); did not recur in 4 subsequent runs incl. full suite — treated as a transient
    locale-load hiccup, not a defect. Watch for it if it reappears.
14. [done] Post-review fixes (code-reviewer agent on diff 6.1.2..HEAD, 2 Medium findings, both verified real
    by hand and FIXED):
    - SECURITY (log leak): config/application.rb:68 filter_parameters was only [:password]; the `?key=` transport
      wrote the plaintext PAT (and legacy api key) into request logs. Now [:password, :key, :token]. Redaction
      only; no request-handling change.
    - CORRECTNESS (toggle no-op): My:: and Admin:: PersonalAccessTokensController#toggle used @token.update(active:)
      which runs validations; validate_expires_on has no `on: :create` guard, so disabling an EXPIRED or
      over-cap token silently failed (update->false, no error shown) while revoke! (update_column) worked. Both
      toggles now use update_column(:active, ...), matching revoke! and bypassing unrelated-attr validation.
      usable? still re-checks active/revoked/expired independently.
    - TEST added: test/functional/my/personal_access_tokens_controller_test.rb
      test_toggle_should_disable_expired_token (uses pat_jsmith_expired fixture). All 4 PAT suites GREEN
      (64 runs, 154 assertions, 0 failures); RuboCop clean on the 4 changed files.
    Reviewer-confirmed-clean (NOT reported, no action needed): legacy path byte-unchanged; admin-scope gating
    sound; SHA256 storage acceptable (no secure_compare needed); sudo/require_admin/require_login/flag guards
    present. (Minor UX-only note: non-admins can see the `admin` scope checkbox in the self-service form; harmless
    due to the admin? intersection gate — left as-is.)
15. Later (NOT in current scope): expiry notifications (30/7/1d, Mailer + cron rake — designed in plan §Deferred);
    optional oauth_scope->token_scope code-only rename.

ALL PLANNED PHASES (0-6) COMPLETE + post-review fixes applied. Feature works end-to-end, tested
(unit/functional/integration) + visually verified, behind Setting rest_api_pat_enabled (default off). Legacy api
key path untouched.

Dev run (for future live checks): rbenv Ruby 3.3.12; dev DB is sqlite (db/redmine_development.sqlite3, gitignored);
admin login = admin / adminpass1 (lang en). Start: RAILS_ENV=development bundle exec rails server -p 3001 -b 127.0.0.1
(with RBENV_VERSION=3.3.12 PATH=$HOME/.rbenv/shims:$PATH).

# 6. Next action

All phases 0-6 done & green, VISUALLY VERIFIED end-to-end, and code-reviewed (2 Medium findings fixed +
regression test). Feature is complete behind the flag. See 43881-claude-workflow/HANDOFF.md for the current
state and the ordered list of remaining OPTIONAL / out-of-scope work (nothing blocking). Next concrete step is a
user decision: (a) finalize/commit the review fixes, (b) run the full functional suite as a final regression
sweep, or (c) pick up a deferred item (expiry notifications / oauth_scope rename). Nothing is in-flight.
