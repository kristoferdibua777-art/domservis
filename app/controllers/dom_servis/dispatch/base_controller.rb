# Copyright (C) 2012-2026 Zammad Foundation, https://zammad-foundation.org/

class DomServis::Dispatch::BaseController < ApplicationController
  prepend_before_action :authenticate_and_authorize!

  private

  def dispatch_job_scope
    scope = policy_scope(DomServis::DispatchJob)
    partner = dispatch_board_partner
    return scope if !partner

    scope.where(organization_id: partner.organization.id)
  end

  def dispatch_board_partner
    return if current_user.permissions?('dom_servis.admin') || !current_user.permissions?('dom_servis.dispatcher')

    @dispatch_board_partner ||= DomServis::Dispatch::BoardPartner.for(current_user)
  end
end
