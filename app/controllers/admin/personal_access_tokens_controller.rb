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

# Administration panel: govern every user's personal access tokens
# (enable/disable and force-invalidate). Tokens are created by users themselves.
class Admin::PersonalAccessTokensController < ApplicationController
  layout 'admin'
  self.main_menu = false

  before_action :require_admin
  before_action :require_pat_enabled
  before_action :find_token, :only => [:revoke, :toggle]

  require_sudo_mode :revoke, :toggle

  def index
    scope = PersonalAccessToken.includes(:user).order(:id)
    scope = scope.where(:user_id => params[:user_id]) if params[:user_id].present?

    @token_count = scope.count
    @limit = per_page_option
    @token_pages = Paginator.new @token_count, @limit, params['page']
    @offset ||= @token_pages.offset
    @tokens = scope.limit(@limit).offset(@offset).to_a
  end

  def revoke
    @token.revoke!
    redirect_to admin_personal_access_tokens_path
  end

  def toggle
    @token.update_column(:active, !@token.active?)
    redirect_to admin_personal_access_tokens_path
  end

  private

  def require_pat_enabled
    render_404 unless Setting.rest_api_pat_enabled?
  end

  def find_token
    @token = PersonalAccessToken.find(params[:id])
  rescue ActiveRecord::RecordNotFound
    render_404
  end
end
