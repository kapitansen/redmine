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

class CreatePersonalAccessTokens < ActiveRecord::Migration[7.2]
  def change
    create_table :personal_access_tokens do |t|
      # user_id kept :integer to match users.id (Redmine uses integer PKs).
      # No DB foreign key: this mirrors the legacy `tokens` table, whose user_id
      # has an index but no FK, so bulk user operations (e.g. User.delete_all) are
      # not blocked. Cleanup is handled at the app level via
      # User has_many :personal_access_tokens, dependent: :delete_all.
      t.integer  :user_id,      null: false
      t.string   :name,         null: false
      t.string   :token_hash,   null: false, limit: 64
      t.text     :scopes
      t.datetime :expires_on,   null: false
      t.datetime :last_used_on
      t.string   :last_used_ip
      t.boolean  :active,       null: false, default: true
      t.datetime :revoked_on
      t.datetime :created_on,   null: false
      t.datetime :updated_on,   null: false
    end

    add_index :personal_access_tokens, :user_id
    add_index :personal_access_tokens, :token_hash, unique: true
  end
end
