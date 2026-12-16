# Copyright (C) 2012-2026 Zammad Foundation, https://zammad-foundation.org/

require 'rails_helper'

RSpec.describe DomServis::AdminMfaReadiness do
  let(:user)     { create(:admin_only) }
  let(:recovery) { instance_double(User::TwoFactorPreference, configuration: { codes: ['synthetic-stored-digest'] }) }

  before do
    allow(user).to receive(:two_factor_configured?).and_return(true)
    allow(user.auth_two_factor).to receive(:user_recovery_codes_exists?).and_return(true)
    allow(user.two_factor_preferences).to receive(:recovery_codes).and_return(recovery)
  end

  it 'recognizes enrollment with available recovery codes' do
    expect(described_class.ready?(user)).to be true
  end

  it 'rejects a missing configured factor' do
    allow(user).to receive(:two_factor_configured?).and_return(false)
    expect(described_class.ready?(user)).to be false
  end

  it 'rejects disabled or absent recovery' do
    allow(user.auth_two_factor).to receive(:user_recovery_codes_exists?).and_return(false)
    expect(described_class.ready?(user)).to be false
  end

  it 'does not treat exhausted recovery codes as available' do
    allow(recovery).to receive(:configuration).and_return({ codes: [] })
    expect(described_class.ready?(user)).to be false
  end

  it 'treats preferences removed during a check as not ready' do
    allow(user.two_factor_preferences).to receive(:recovery_codes).and_return(nil)
    expect(described_class.ready?(user)).to be false
  end
end
