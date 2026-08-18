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

# Self-service management of the current user's personal access tokens.
class My::PersonalAccessTokensController < ApplicationController
  self.main_menu = false

  before_action :require_login
  before_action :require_pat_enabled
  before_action :find_token, :only => [:revoke, :toggle]
  require_sudo_mode :create, :revoke, :toggle

  def index
    load_tokens
    @token = new_token
  end

  def create
    @token = PersonalAccessToken.new(:user => User.current)
    @token.safe_attributes = params[:personal_access_token]
    plain = @token.generate_token

    if @token.save
      # The plaintext secret is shown only on this response; it is never stored.
      @plain_token = plain
      @token = new_token
      load_tokens
      flash.now[:notice] = l(:notice_successful_create)
    else
      load_tokens
    end
    render :action => 'index'
  end

  def revoke
    @token.revoke!
    redirect_to personal_access_tokens_path
  end

  def toggle
    @token.update_column(:active, !@token.active?)
    redirect_to personal_access_tokens_path
  end

  private

  def load_tokens
    # @user is used by the shared my/_sidebar partial rendered in the index view.
    @user = User.current
    @tokens = @user.personal_access_tokens.order(:id)
  end

  def new_token
    PersonalAccessToken.new(
      :expires_on => PersonalAccessToken.default_expiration,
      :scopes => PersonalAccessToken.default_scope_names.join(' ')
    )
  end

  def require_pat_enabled
    render_404 unless Setting.rest_api_pat_enabled?
  end

  def find_token
    @token = User.current.personal_access_tokens.find(params[:id])
  rescue ActiveRecord::RecordNotFound
    render_404
  end
end
