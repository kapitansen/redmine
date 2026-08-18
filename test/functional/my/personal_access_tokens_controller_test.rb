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

class My::PersonalAccessTokensControllerTest < Redmine::ControllerTest
  def setup
    User.current = nil
    Setting.rest_api_pat_enabled = '1'
    @request.session[:user_id] = 2
  end

  def teardown
    Setting.rest_api_pat_enabled = '0'
    User.current = nil
  end

  def test_index_should_require_login
    @request.session[:user_id] = nil
    get :index
    assert_response :found
    assert_redirected_to '/login?back_url=' + CGI.escape('http://test.host/my/personal_access_tokens')
  end

  def test_index_should_return_404_when_feature_disabled
    with_settings :rest_api_pat_enabled => '0' do
      get :index
      assert_response :not_found
    end
  end

  def test_index_should_list_only_current_user_tokens
    get :index
    assert_response :success

    assert_select 'td.name', :text => 'CI token'            # jsmith's (user 2)
    assert_select 'td.name', :text => 'Admin token', :count => 0 # user 1's, must not leak
  end

  def test_index_should_show_the_new_token_form_with_default_scopes
    get :index
    assert_response :success

    assert_select 'form[action=?]', '/my/personal_access_tokens'
    assert_select 'input[name=?][value=?][checked=checked]',
                  'personal_access_token[scopes][]', 'view_issues'
  end

  def test_create_should_create_token_and_show_plaintext_once
    assert_difference 'PersonalAccessToken.count' do
      post :create, :params => {
        :personal_access_token => {
          :name => 'My CI token',
          :scopes => ['view_issues', 'view_project'],
          :expires_on => 30.days.from_now.to_date.to_s
        }
      }
    end
    assert_response :success
    assert_select '#new-personal-access-token pre', :text => /\Arm_pat_/

    token = PersonalAccessToken.order(:id).last
    assert_equal 2, token.user_id
    assert_equal 'My CI token', token.name
    assert_equal 'view_issues view_project', token.scopes
    # the stored value is the hash, never the plaintext
    assert_no_match(/\Arm_pat_/, token.token_hash)
  end

  # The plaintext is rendered only on the create response; it is never stored,
  # so it must not reappear on any later visit to the list.
  def test_created_token_plaintext_is_not_shown_on_later_visits
    post :create, :params => {
      :personal_access_token => {
        :name => 'My CI token',
        :scopes => ['view_issues'],
        :expires_on => 30.days.from_now.to_date.to_s
      }
    }
    assert_response :success
    plaintext = css_select('#new-personal-access-token pre').text
    assert plaintext.start_with?('rm_pat_')

    get :index
    assert_response :success
    assert_select '#new-personal-access-token', :count => 0
    assert_not_includes @response.body, plaintext
  end

  def test_create_should_reject_token_without_scope
    assert_no_difference 'PersonalAccessToken.count' do
      post :create, :params => {
        :personal_access_token => {
          :name => 'No scope',
          :expires_on => 30.days.from_now.to_date.to_s
        }
      }
    end
    assert_response :success
    assert_select '#errorExplanation'
  end

  def test_create_should_reject_unknown_scope
    assert_no_difference 'PersonalAccessToken.count' do
      post :create, :params => {
        :personal_access_token => {
          :name => 'Bad scope',
          :scopes => ['view_issues', 'not_a_permission'],
          :expires_on => 30.days.from_now.to_date.to_s
        }
      }
    end
    assert_response :success
    assert_select '#errorExplanation'
  end

  def test_revoke_should_set_revoked_on
    token = personal_access_tokens(:pat_jsmith_active)
    post :revoke, :params => {:id => token.id}
    assert_redirected_to '/my/personal_access_tokens'
    assert token.reload.revoked?
  end

  def test_toggle_should_disable_then_enable
    token = personal_access_tokens(:pat_jsmith_active)
    assert token.active?

    post :toggle, :params => {:id => token.id}
    assert_not token.reload.active?

    post :toggle, :params => {:id => token.id}
    assert token.reload.active?
  end

  def test_toggle_should_disable_expired_token
    token = personal_access_tokens(:pat_jsmith_expired)
    assert token.active?
    assert token.expired?

    post :toggle, :params => {:id => token.id}
    assert_redirected_to '/my/personal_access_tokens'
    assert_not token.reload.active?
  end

  def test_should_not_revoke_another_users_token
    other = personal_access_tokens(:pat_admin_active) # user 1
    post :revoke, :params => {:id => other.id}
    assert_response :not_found
    assert_not other.reload.revoked?
  end
end
