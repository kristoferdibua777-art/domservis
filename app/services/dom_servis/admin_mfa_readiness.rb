# Copyright (C) 2012-2026 Zammad Foundation, https://zammad-foundation.org/

module DomServis
  class AdminMfaReadiness
    ENFORCED_ROLES = 'two_factor_authentication_enforce_role_ids'.freeze

    def self.enforce!(role_id)
      role = Role.with_permissions(%w[admin admin.security]).find(role_id)
      setting = Setting.find_by!(name: ENFORCED_ROLES)

      setting.with_lock do
        administrators = User.with_permissions('admin.security').to_a
        role_members = User.joins(:roles).where(users: { active: true }, roles: { id: role.id }).distinct.to_a

        return false if administrators.size < 2 || role_members.empty?
        return false if !(administrators | role_members).all? { |user| ready?(user) }

        selected = Array(setting.state_current[:value]).map(&:to_i)
        setting.update!(state_current: { value: selected | [role.id] }) if !selected.include?(role.id)
        true
      end
    end

    def self.ready?(user)
      return false if !user.two_factor_configured? || !user.auth_two_factor.user_recovery_codes_exists?

      recovery_codes = user.two_factor_preferences.recovery_codes
      Array(recovery_codes&.configuration&.dig(:codes)).any?(&:present?)
    end
  end
end
