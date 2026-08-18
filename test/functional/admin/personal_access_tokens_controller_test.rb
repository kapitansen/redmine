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

class Admin::PersonalAccessTokensControllerTest < Redmine::ControllerTest
  def setup
    User.current = nil
    Setting.rest_api_pat_enabled = '1'
    @request.session[:user_id] = 1 # admin
  end

  def teardown
    Setting.rest_api_pat_enabled = '0'
    User.current = nil
  end

  def test_index_should_require_admin
    @request.session[:user_id] = 2 # not an admin
    get :index
    assert_response :forbidden
  end

  def test_index_should_return_404_when_feature_disabled
    with_settings :rest_api_pat_enabled => '0' do
      get :index
      assert_response :not_found
    end
  end

  def test_index_should_list_tokens_across_users
    get :index
    assert_response :success

    assert_select 'td.name', :text => 'CI token'    # jsmith (user 2)
    assert_select 'td.name', :text => 'Admin token' # admin (user 1)
  end

  def test_index_should_filter_by_user
    get :index, :params => {:user_id => 2}
    assert_response :success

    assert_select 'td.name', :text => 'CI token'
    assert_select 'td.name', :text => 'Admin token', :count => 0
  end

  def test_revoke_should_force_invalidate_any_users_token
    token = personal_access_tokens(:pat_jsmith_active)
    post :revoke, :params => {:id => token.id}
    assert_redirected_to '/admin/personal_access_tokens'
    assert token.reload.revoked?
  end

  def test_toggle_should_disable_any_users_token
    token = personal_access_tokens(:pat_jsmith_active)
    assert token.active?
    post :toggle, :params => {:id => token.id}
    assert_redirected_to '/admin/personal_access_tokens'
    assert_not token.reload.active?
  end

  def test_revoke_should_require_admin
    @request.session[:user_id] = 2
    token = personal_access_tokens(:pat_jsmith_active)
    post :revoke, :params => {:id => token.id}
    assert_response :forbidden
    assert_not token.reload.revoked?
  end

  def test_admin_menu_should_link_to_panel_when_enabled
    with_settings :rest_api_enabled => '1', :rest_api_pat_enabled => '1' do
      get :index
      assert_response :success
      assert_select 'div#admin-menu a[href=?]', '/admin/personal_access_tokens'
    end
  end
end
