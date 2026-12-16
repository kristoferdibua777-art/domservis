# Copyright (C) 2012-2026 Zammad Foundation, https://zammad-foundation.org/

require 'rails_helper'

RSpec.describe 'DomServis partner board job scope', authenticated_as: :dispatcher, current_user_id: 1, type: :request do
  let(:dispatcher) do
    create(:agent).tap do |user|
      user.roles << Role.find_by!(name: 'Dom-Servis Dispatcher')
    end
  end
  let(:admin) do
    create(:admin).tap do |user|
      user.roles << Role.find_by!(name: 'Dom-Servis Admin')
    end
  end
  let(:organization)       { create(:organization) }
  let(:other_organization) { create(:organization) }
  let(:partner)            { DomServis::Dispatch::BoardPartner.new(source: nil, organization:) }

  before do
    DomServis::DispatchRoleCatalog.sync!(actor_id: 1)
    allow(DomServis::Dispatch::BoardPartner).to receive(:for).with(dispatcher).and_return(partner)
    allow_any_instance_of(DomServis::Dispatch::JobsController).to receive(:sync_backing_ticket!).and_return(true)
  end

  def create_job(organization)
    DomServis::DispatchJob.create!(
      organization:,
      service_type: 'Synthetic service',
      address:      'Synthetic address',
      client_phone: '+79001234567',
      visit_day:    'mon',
      visit_date:   '2026-03-23',
      visit_time:   '09:30',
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

  it 'keeps organization membership unchanged on a partner board edit', :aggregate_failures do
    job = create_job(organization)
    url = "/api/v1/dom_servis/dispatch/jobs/#{job.id}"

    put url, params: { address: 'Updated synthetic address', organization_id: organization.id }, as: :json

    expect(response).to have_http_status(:ok)
    expect(job.reload.address).to eq('Updated synthetic address')

    put url, params: { organization_id: other_organization.id }, as: :json

    expect(response).to have_http_status(:forbidden)
    expect(job.reload.organization_id).to eq(organization.id)
  end

  context 'with an internal dispatcher without a board organization' do
    let(:partner) { nil }

    it 'retains the internal dispatch list', :aggregate_failures do
      jobs = [create_job(organization), create_job(other_organization), create_job(nil)]

      get '/api/v1/dom_servis/dispatch/jobs', as: :json

      expect(response).to have_http_status(:ok)
      expect(json_response.pluck('id')).to match_array(jobs.map(&:id))
    end
  end

  context 'with a DomServis administrator', authenticated_as: :admin do
    it 'retains the administrative dispatch list', :aggregate_failures do
      jobs = [create_job(organization), create_job(other_organization), create_job(nil)]

      get '/api/v1/dom_servis/dispatch/jobs', as: :json

      expect(response).to have_http_status(:ok)
      expect(json_response.pluck('id')).to match_array(jobs.map(&:id))
    end
  end
end
