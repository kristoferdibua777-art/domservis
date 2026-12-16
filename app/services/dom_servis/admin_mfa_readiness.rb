# Copyright (C) 2012-2026 Zammad Foundation, https://zammad-foundation.org/

module DomServis
  class AdminMfaReadiness
    def self.ready?(user)
      return false if !user.two_factor_configured? || !user.auth_two_factor.user_recovery_codes_exists?

      recovery_codes = user.two_factor_preferences.recovery_codes
      Array(recovery_codes&.configuration&.dig(:codes)).any?(&:present?)
    end
  end
end
