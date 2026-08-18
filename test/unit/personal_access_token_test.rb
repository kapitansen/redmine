# frozen_string_literal: true

# Redmine - project management software
# Copyright (C) 2006-  Jean-Philippe Lang
#
# This program is free software; you can redistribute it and/or
# modify it under the terms of the GNU General Public License
# as published by the Free Software Foundation; either version 2
# of the License, or (at your option) any later version.
#
# This program is distributed in the hope that it will be useful,
# but WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
# GNU General Public License for more details.
#
# You should have received a copy of the GNU General Public License
# along with this program; if not, write to the Free Software
# Foundation, Inc., 51 Franklin Street, Fifth Floor, Boston, MA  02110-1301, USA.

require_relative '../test_helper'

class PersonalAccessTokenTest < ActiveSupport::TestCase
  # Plaintext secrets matching the fixtures' token_hash values.
  ACTIVE_PLAIN   = "rm_pat_#{'a' * 64}"
  EXPIRED_PLAIN  = "rm_pat_#{'b' * 64}"
  REVOKED_PLAIN  = "rm_pat_#{'c' * 64}"
  INACTIVE_PLAIN = "rm_pat_#{'d' * 64}"

  def setup
    User.current = nil
  end

  def build_token(attrs = {})
    PersonalAccessToken.new({
      :user => User.find(2),
      :name => 'Test token',
      :scopes => 'view_issues',
      :expires_on => 30.days.from_now
    }.merge(attrs))
  end

  # --- token generation / hashing ---------------------------------------

  def test_generate_token_returns_prefixed_plaintext_and_stores_hash
    pat = build_token
    plain = pat.generate_token

    assert plain.start_with?('rm_pat_')
    assert_equal plain, pat.plain_token
    assert_equal Digest::SHA256.hexdigest(plain), pat.token_hash
    assert_equal 64, pat.token_hash.length
  end

  def test_generate_token_and_authenticate_roundtrip
    pat = build_token
    plain = pat.generate_token
    pat.save!

    assert_equal pat, PersonalAccessToken.authenticate(plain)
  end

  # --- authenticate ------------------------------------------------------

  def test_authenticate_returns_usable_token
    assert_equal personal_access_tokens(:pat_jsmith_active),
                 PersonalAccessToken.authenticate(ACTIVE_PLAIN)
  end

  def test_authenticate_rejects_wrong_secret
    assert_nil PersonalAccessToken.authenticate("rm_pat_#{'f' * 64}")
  end

  def test_authenticate_rejects_secret_without_prefix
    assert_nil PersonalAccessToken.authenticate('a' * 40)
    assert_nil PersonalAccessToken.authenticate('')
    assert_nil PersonalAccessToken.authenticate(nil)
  end

  def test_authenticate_rejects_expired_token
    assert_nil PersonalAccessToken.authenticate(EXPIRED_PLAIN)
  end

  def test_authenticate_rejects_revoked_token
    assert_nil PersonalAccessToken.authenticate(REVOKED_PLAIN)
  end

  def test_authenticate_rejects_inactive_token
    assert_nil PersonalAccessToken.authenticate(INACTIVE_PLAIN)
  end

  # --- state helpers -----------------------------------------------------

  def test_usable_reflects_active_expired_revoked
    assert personal_access_tokens(:pat_jsmith_active).usable?
    assert_not personal_access_tokens(:pat_jsmith_expired).usable?
    assert_not personal_access_tokens(:pat_jsmith_revoked).usable?
    assert_not personal_access_tokens(:pat_jsmith_inactive).usable?
  end

  def test_revoke_sets_revoked_on_and_is_permanent
    pat = personal_access_tokens(:pat_jsmith_active)
    pat.revoke!

    assert pat.revoked?
    assert_not pat.usable?
    assert_not_nil pat.reload.revoked_on
  end

  def test_revoke_is_idempotent
    pat = personal_access_tokens(:pat_jsmith_revoked)
    original = pat.revoked_on
    pat.revoke!

    assert_equal original.to_i, pat.reload.revoked_on.to_i
  end

  # --- last-used tracking (throttled) ------------------------------------

  def test_touch_last_used_records_when_stale
    pat = personal_access_tokens(:pat_jsmith_active)
    assert_nil pat.last_used_on

    pat.touch_last_used!('10.0.0.1')
    pat.reload

    assert_not_nil pat.last_used_on
    assert_equal '10.0.0.1', pat.last_used_ip
  end

  def test_touch_last_used_is_throttled_when_recent
    pat = personal_access_tokens(:pat_jsmith_active)
    pat.update_columns(:last_used_on => 1.minute.ago, :last_used_ip => '1.1.1.1')

    pat.touch_last_used!('2.2.2.2')

    assert_equal '1.1.1.1', pat.reload.last_used_ip
  end

  # The real in-use path: a non-nil but stale timestamp (older than the
  # throttle window) must be rewritten. Guards against a flipped comparison.
  def test_touch_last_used_rewrites_when_stale_non_nil
    pat = personal_access_tokens(:pat_jsmith_active)
    pat.update_columns(:last_used_on => 20.minutes.ago, :last_used_ip => '1.1.1.1')

    pat.touch_last_used!('2.2.2.2')
    pat.reload

    assert_equal '2.2.2.2', pat.last_used_ip
    assert pat.last_used_on > PersonalAccessToken::LAST_USED_THROTTLE.ago
  end

  # --- scopes ------------------------------------------------------------

  def test_scopes_accepts_array_and_ignores_blanks
    pat = build_token(:scopes => ['view_issues', 'view_project', ''])

    assert_equal 'view_issues view_project', pat.scopes
    assert_equal [:view_issues, :view_project], pat.scope_list
  end

  def test_available_scopes_include_permissions_and_admin
    assert_includes PersonalAccessToken.available_scopes, 'view_issues'
    assert_includes PersonalAccessToken.available_scopes, 'admin'
  end

  def test_default_scopes_are_safe_view_only
    defaults = PersonalAccessToken.default_scope_names

    assert_includes defaults, 'view_issues'
    assert_includes defaults, 'view_project'
    assert_not_includes defaults, 'close_project'
    assert_not_includes defaults, 'delete_project'
    assert_empty(defaults - PersonalAccessToken.available_scopes)
  end

  # --- validations -------------------------------------------------------

  def test_valid_token_passes_validation
    pat = build_token
    pat.generate_token

    assert pat.valid?
  end

  def test_name_is_required
    pat = build_token(:name => '')
    pat.generate_token

    assert_not pat.valid?
    assert pat.errors[:name].present?
  end

  def test_expires_on_is_required
    pat = build_token(:expires_on => nil)
    pat.generate_token

    assert_not pat.valid?
    assert pat.errors[:expires_on].present?
  end

  def test_expires_on_cannot_be_in_the_past
    pat = build_token(:expires_on => 1.day.ago)
    pat.generate_token

    assert_not pat.valid?
    assert_includes pat.errors.full_messages, 'Expiration cannot be in the past'
  end

  def test_expires_on_cannot_exceed_max_lifetime
    with_settings :pat_max_lifetime_days => 90 do
      pat = build_token(:expires_on => 120.days.from_now)
      pat.generate_token

      assert_not pat.valid?
      assert_includes pat.errors.full_messages, 'Expiration cannot be more than 90 days from now'
    end
  end

  def test_at_least_one_scope_is_required
    pat = build_token(:scopes => '')
    pat.generate_token

    assert_not pat.valid?
    assert_includes pat.errors.full_messages, 'Scopes cannot be empty (select at least one)'
  end

  def test_unknown_scope_is_rejected
    pat = build_token(:scopes => 'view_issues not_a_permission')
    pat.generate_token

    assert_not pat.valid?
    assert_includes pat.errors.full_messages, 'Scopes includes unknown values: not_a_permission'
  end

  def test_token_hash_must_be_unique
    pat = build_token
    pat.token_hash = personal_access_tokens(:pat_jsmith_active).token_hash

    assert_not pat.valid?
  end

  # --- helpers -----------------------------------------------------------

  def test_default_expiration_uses_setting
    with_settings :pat_default_lifetime_days => 30 do
      assert_in_delta 30.days.from_now.to_i, PersonalAccessToken.default_expiration.to_i, 5
    end
  end

  def test_default_expiration_is_clamped_to_max_lifetime
    with_settings :pat_default_lifetime_days => 120, :pat_max_lifetime_days => 90 do
      assert_in_delta 90.days.from_now.to_i, PersonalAccessToken.default_expiration.to_i, 5
    end
  end
end
