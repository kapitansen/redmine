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

require 'digest'

class PersonalAccessToken < ApplicationRecord
  include Redmine::SafeAttributes

  # Human-readable prefix on the plaintext secret (helps secret scanning and
  # lets the auth layer tell a PAT apart from a legacy API key before any DB hit).
  PREFIX = 'rm_pat_'
  # Number of random bytes; SecureRandom.hex doubles it -> 64 hex chars.
  TOKEN_RANDOM_BYTES = 32
  # last_used_on is only rewritten when older than this, to avoid a DB write
  # on every single API request.
  LAST_USED_THROTTLE = 10.minutes

  belongs_to :user

  safe_attributes 'name', 'scopes', 'expires_on'

  validates :name, presence: true
  validates :token_hash, presence: true, uniqueness: true
  validates :expires_on, presence: true
  validate :validate_expires_on
  validate :validate_scopes

  # The plaintext secret, available only on the instance that generated it
  # (right after #generate_token). It is never stored, only its SHA256 hash is.
  attr_reader :plain_token

  class << self
    # Returns the list of scope names a token may carry: every permission name
    # (same vocabulary the OAuth2 provider uses) plus :admin.
    def available_scopes
      (Redmine::AccessControl.permissions.map(&:name) + [:admin]).map(&:to_s)
    end

    # Curated, safe read-only default preselected in the creation form.
    # Derived from the permissions flagged :read, minus the destructive outliers
    # that are (surprisingly) also flagged :read in Redmine::AccessControl.
    # NB: NOT named default_scopes -- that is a reserved ActiveRecord class method.
    def default_scope_names
      names = Redmine::AccessControl.permissions.select(&:read?).map(&:name)
      (names - [:close_project, :delete_project]).map(&:to_s)
    end

    # Expiration used when the user does not pick one. Clamped to the hard cap
    # so a misconfiguration (default > max) never pre-fills an invalid expiry.
    def default_expiration
      days = Setting.pat_default_lifetime_days.to_i
      max = Setting.pat_max_lifetime_days.to_i
      days = max if max > 0 && days > max
      days.days.from_now
    end

    def generate_token_value
      "#{PREFIX}#{Redmine::Utils.random_hex(TOKEN_RANDOM_BYTES)}"
    end

    def digest(token)
      Digest::SHA256.hexdigest(token.to_s)
    end

    # Returns the usable token matching the given plaintext secret, or nil.
    # Direct indexed lookup on the (non-reversible) hash; no cross-row
    # secure_compare needed.
    def authenticate(token)
      return nil unless token.to_s.start_with?(PREFIX)

      token = find_by(:token_hash => digest(token))
      token if token&.usable?
    end
  end

  # Assigns a fresh secret to this (unsaved) token and returns the plaintext once.
  def generate_token
    @plain_token = self.class.generate_token_value
    self.token_hash = self.class.digest(@plain_token)
    @plain_token
  end

  # Accept scopes either as a String ("a b c") or an Array of names.
  def scopes=(value)
    value = value.reject(&:blank?).join(' ') if value.is_a?(Array)
    super # forwards the (possibly reassigned) value
  end

  def scope_list
    scopes.to_s.split.map(&:to_sym)
  end

  def expired?
    expires_on.present? && expires_on < Time.now
  end

  def revoked?
    revoked_on.present?
  end

  # Usable = enabled by its owner/admin, not force-invalidated, not expired.
  def usable?
    active? && !revoked? && !expired?
  end

  # Permanent force-invalidation. Distinct from the reversible +active+ toggle.
  def revoke!
    update_column(:revoked_on, Time.now) unless revoked?
  end

  # Records usage for abandoned-token detection, throttled to avoid a write per
  # request. Skips validations and does not bump updated_on.
  def touch_last_used!(ip = nil)
    return if last_used_on.present? && last_used_on > LAST_USED_THROTTLE.ago

    update_columns(:last_used_on => Time.now, :last_used_ip => ip)
  end

  private

  def validate_expires_on
    return if expires_on.blank?

    if expires_on < Time.now
      errors.add(:expires_on, :pat_expiration_in_past)
    else
      max = Setting.pat_max_lifetime_days.to_i
      if max > 0 && expires_on.to_date > max.days.from_now.to_date
        errors.add(:expires_on, :pat_expiration_too_far, :count => max)
      end
    end
  end

  def validate_scopes
    list = scope_list
    if list.empty?
      errors.add(:scopes, :pat_scopes_empty)
    else
      unknown = list.map(&:to_s) - self.class.available_scopes
      errors.add(:scopes, :pat_scopes_unknown, :scopes => unknown.join(', ')) if unknown.any?
    end
  end
end
