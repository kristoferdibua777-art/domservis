# Copyright (C) 2012-2026 Zammad Foundation, https://zammad-foundation.org/

require 'rails_helper'

RSpec.describe DomServis::Intake::TextDraft do
  let(:today)  { Date.new(2026, 10, 14) }
  let(:text)   { 'Котёл Baxi не греет. Адрес: ул. Ленина 5, кв. 12. Тел 8 900 123-45-67, Ирина' }

  def draft(value = text)
    described_class.new(text: value, today:).call
  end

  def check_texts(result)
    result[:checks].map { |check| "#{check[:level]}: #{check[:text]}" }
  end

  context 'without GigaChat' do
    it 'fills the draft by the rules and names a new client', :aggregate_failures do
      result = draft

      expect(result[:draft]).to include(
        client_phone: '+79001234567',
        address:      'ул. Ленина 5, кв. 12',
        priority:     'high',
        description:  'Котёл Baxi не греет.',
        comment:      "Исходный текст:\n#{text}",
      )
      expect(result[:ai]).to eq(enabled: false, used: false, model: nil, error: nil)
      expect(check_texts(result)).to include('info: Новый клиент — он появится в базе, когда заявка будет создана.')
      expect(result[:client]).to be_nil
    end

    it 'adds the work tags of the kind of work' do
      expect(draft[:draft][:work_tags]).to eq(['Газовый котёл', 'Не греет', 'Baxi'])
    end

    it 'reports what is missing', :aggregate_failures do
      result = draft('Здравствуйте, сколько стоит обслуживание котла?')

      expect(check_texts(result)).to include(
        'error: Телефон клиента не найден — без него заявку не создать.',
        'error: Адрес не найден — уточните у клиента.',
        'warning: Имя клиента не найдено — спросите у клиента.',
      )
    end

    it 'keeps a text that is only the description without a comment' do
      expect(draft('Котёл не греет')[:draft]).to include(description: 'Котёл не греет').and(not_include(:comment))
    end
  end

  it 'parses locally even when external AI settings were previously enabled', :aggregate_failures do
    Setting.set(DomServis::Intake::AISettings::SETTING_NAME, { 'enabled' => true, 'auth_key' => 'synthetic-test-key' })

    allow(DomServis::Intake::AIParser).to receive(:new).and_call_original

    result = draft("#{text}. Завтра в 10:00")

    expect(DomServis::Intake::AIParser).not_to have_received(:new)
    expect(result[:draft]).to include(
      client_phone: '+79001234567',
      address:      'ул. Ленина 5, кв. 12',
      visit_date:   '2026-10-15',
      visit_time:   '10:00',
    )
    expect(result[:ai]).to eq(enabled: false, used: false, model: nil, error: nil)
  end

  context 'with a known client' do
    let!(:client) { create(:customer, firstname: 'Ирина', lastname: 'Смирнова', email: 'irina.smirnova@example.com', phone: '+79001234567') }

    before do
      create_job(service_type: 'Газовый котёл: Не греет', address: 'ул. Ленина 5, кв. 12', client_phone: '8 (900) 123-45-67', status: 'pool', ticket: create(:ticket))
      create_job(service_type: 'Сантехника', address: 'Советский пр. 10', client_phone: '+79001234567', status: 'cancelled')
    end

    def create_job(**attributes)
      DomServis::DispatchJob.create!(visit_day: 'mon', visit_date: '2026-10-12', priority: 'medium', source: 'manual', **attributes)
    end

    it 'compares the draft with the client and the earlier jobs', :aggregate_failures do
      result = draft('Мария, тел. 89001234567, котёл течёт, ул. Нева 1')
      open_job = DomServis::DispatchJob.find_by(status: 'pool')

      expect(check_texts(result)).to include(
        "ok: Клиент есть в базе: #{client.fullname}.",
        "warning: В базе клиент записан как «#{client.fullname}», в тексте — «Мария».",
        "warning: У клиента уже есть открытая заявка № #{open_job.ticket.number} (на стенде): Газовый котёл: Не греет.",
      )
      expect(check_texts(result).grep(%r{открытая заявка.*Сантехника})).to be_empty
      expect(result[:client]).to include(name: client.fullname, jobs_count: 2)
    end

    it 'takes the name from the database when the text has none' do
      expect(draft('89001234567 котёл не греет ул. Ленина 5')[:draft][:client_name]).to eq(client.fullname)
    end

    it 'warns when the phone belongs to several clients' do
      create(:customer, firstname: 'Пётр', email: 'petr@example.com', mobile: '8 900 123 45 67')

      expect(check_texts(draft('89001234567 котёл не греет ул. Ленина 5')).grep(%r{\Aerror: Номер записан у нескольких клиентов})).to be_present
    end
  end
end
