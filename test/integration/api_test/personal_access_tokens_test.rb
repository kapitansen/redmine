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

require_relative '../../test_helper'

class Redmine::ApiTest::PersonalAccessTokensTest < Redmine::ApiTest::Base
  def setup
    super
    Setting.rest_api_pat_enabled = '1'
  end

  def teardown
    super
    Setting.rest_api_pat_enabled = '0'
    User.current = nil
  end

  # Builds and persists a PAT for the given user, returning [token, plaintext].
  def create_pat(user, scopes: 'view_issues', **overrides)
    attrs = {
      :user => user, :name => 'test',
      :scopes => scopes, :expires_on => 30.days.from_now
    }.merge(overrides)
    pat = PersonalAccessToken.new(attrs)
    plain = pat.generate_token
    pat.save!
    [pat, plain]
  end

  # --- transports (param / header / HTTP Basic username) -----------------

  def test_should_accept_pat_as_parameter
    _pat, token = create_pat(User.find(2))
    get "/users/current.xml?key=#{token}"
    assert_response :ok
    assert_select 'user > id', :text => '2'
  end

  def test_should_accept_pat_as_request_header
    _pat, token = create_pat(User.find(2))
    get '/users/current.xml', :headers => {'X-Redmine-API-Key' => token}
    assert_response :ok
    assert_select 'user > id', :text => '2'
  end

  def test_should_accept_pat_as_http_basic_username
    _pat, token = create_pat(User.find(2))
    get '/users/current.xml', :headers => credentials(token, 'X')
    assert_response :ok
    assert_select 'user > id', :text => '2'
  end

  # --- feature flag ------------------------------------------------------

  def test_should_reject_pat_when_feature_disabled
    _pat, token = create_pat(User.find(2))
    with_settings :rest_api_pat_enabled => '0' do
      get "/users/current.xml?key=#{token}"
      assert_response :unauthorized
    end
  end

  # --- invalid / unusable tokens -----------------------------------------

  def test_should_reject_unknown_pat
    get "/users/current.xml?key=rm_pat_#{'f' * 64}"
    assert_response :unauthorized
  end

  def test_should_reject_expired_pat
    _pat, token = create_pat(User.find(2))
    PersonalAccessToken.last.update_column(:expires_on, 1.day.ago)
    get "/users/current.xml?key=#{token}"
    assert_response :unauthorized
  end

  def test_should_reject_revoked_pat
    pat, token = create_pat(User.find(2))
    pat.revoke!
    get "/users/current.xml?key=#{token}"
    assert_response :unauthorized
  end

  def test_should_reject_inactive_pat
    _pat, token = create_pat(User.find(2), :active => false)
    get "/users/current.xml?key=#{token}"
    assert_response :unauthorized
  end

  def test_should_reject_pat_of_locked_user
    user = User.find(2)
    _pat, token = create_pat(user)
    user.update_column(:status, User::STATUS_LOCKED)
    get "/users/current.xml?key=#{token}"
    assert_response :unauthorized
  end

  # --- legacy API key still works (regression) ---------------------------

  def test_should_still_accept_legacy_api_key
    user = User.generate!
    token = Token.create!(:user => user, :action => 'api')
    get "/users/current.xml?key=#{token.value}"
    assert_response :ok
  end

  # --- scope enforcement -------------------------------------------------

  def test_scope_should_allow_permitted_action
    _pat, token = create_pat(User.find(2), :scopes => 'view_issues')
    get "/issues/1.xml?key=#{token}"
    assert_response :ok
  end

  def test_scope_should_deny_action_outside_scope
    _pat, token = create_pat(User.find(2), :scopes => 'view_project')
    get "/issues/1.xml?key=#{token}"
    assert_response :forbidden
  end

  def test_admin_scope_is_required_for_admin_actions
    admin = User.find(1)
    assert admin.admin?

    _pat, token = create_pat(admin, :scopes => 'view_issues')
    get "/users.xml?key=#{token}"
    assert_response :forbidden
  end

  def test_admin_scope_grants_admin_actions
    admin = User.find(1)
    _pat, token = create_pat(admin, :scopes => 'view_issues admin')
    get "/users.xml?key=#{token}"
    assert_response :ok
  end

  # --- last-used tracking ------------------------------------------------

  def test_successful_request_records_last_used
    pat, token = create_pat(User.find(2))
    assert_nil pat.last_used_on

    get "/users/current.xml?key=#{token}"
    assert_response :ok

    assert_not_nil pat.reload.last_used_on
  end
end
