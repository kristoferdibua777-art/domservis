# Copyright (C) 2012-2026 Zammad Foundation, https://zammad-foundation.org/

require 'rails_helper'

RSpec.describe 'DomServis partner board job scope', authenticated_as: :dispatcher, type: :request do
  let(:dispatcher) do
    create(:agent).tap do |user|
      user.roles << Role.find_by!(name: 'Dom-Servis Dispatcher')
    end
  end
  let(:organization) { create(:organization) }
  let(:other_organization) { create(:organization) }
  let(:partner) { DomServis::Dispatch::BoardPartner.new(source: nil, organization:) }

  before do
    DomServis::DispatchRoleCatalog.sync!(actor_id: 1)
    allow(DomServis::Dispatch::BoardPartner).to receive(:for).with(dispatcher).and_return(partner)
  end

  def create_job(organization)
    DomServis::DispatchJob.create!(
      organization:,
      service_type: 'Synthetic service',
      address:      'Synthetic address',
      client_phone: '+79001234567',
      visit_day:    'mon',
      visit_date:   '2026-03-23',
      priority:     'medium',
      status:       'pool',
      source:       'manual',
    )
  end

  it 'lists only jobs in the configured board organization', :aggregate_failures do
    visible = create_job(organization)
    create_job(other_organization)
    create_job(nil)

    get '/api/v1/dom_servis/dispatch/jobs', as: :json

    expect(response).to have_http_status(:ok)
    expect(json_response.pluck('id')).to eq([visible.id])
  end
end
