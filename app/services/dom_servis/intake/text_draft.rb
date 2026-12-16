# Copyright (C) 2012-2026 Zammad Foundation, https://zammad-foundation.org/

# Turns a client message pasted on the dispatch board into a draft of the new
# job form and checks it (decision 2026-10-14: the AI prepares and checks the
# draft, a person creates the job).
#
# Live customer messages are parsed locally. External connectivity checks
# use a fixed synthetic sample and never take a dispatch message.
class DomServis::Intake::TextDraft
  MAX_LENGTH = 6000
  OPEN_STATUSES = %w[pool taken in_progress done].freeze
  STATUS_LABELS = {
    'pool'        => 'на стенде',
    'taken'       => 'взята мастером',
    'in_progress' => 'в работе',
    'done'        => 'выполнена, не закрыта',
  }.freeze

  def initialize(text:, today: nil)
    @text = text.to_s.strip
    @today = today || Time.use_zone(Setting.get('timezone_default').presence || 'UTC') { Time.zone.today }
    @checks = []
  end

  attr_reader :text, :today, :checks

  def call
    rules = DomServis::Intake::TextParser.new(text, today:).call
    draft = draft_from_rules(rules)
    client = check_draft(draft, rules[:phones])

    {
      draft:  draft.compact,
      filled: draft.compact.keys,
      phones: rules[:phones],
      checks: checks,
      client: client,
      ai:     { enabled: false, used: false, model: nil, error: nil },
    }
  end

  private

  def add_check(level, field, message)
    checks << { level:, field:, text: message }
  end

  def draft_from_rules(rules)
    visit_date = rules[:visit_date]
    draft = {
      client_phone: rules[:phones].first,
      client_name:  rules[:client_name],
      address:      rules[:address],
      service_type: rules[:service_type],
      priority:     rules[:priority],
      visit_date:   visit_date,
      visit_day:    visit_date && DomServis::Intake::TextParser::VISIT_DAYS[Date.parse(visit_date).wday],
      visit_time:   rules[:visit_time],
      description:  rules[:description],
    }
    draft[:work_tags] = work_tags(draft)
    # The description leaves out the contacts and greetings; the job keeps
    # the whole message in case something was cut out by mistake.
    draft[:comment] = "Исходный текст:\n#{text}" if draft[:description] != text
    draft
  end

  # Dictionary tags from the kind of work and the client's words, without
  # the contacts (see DomServis::WorkTagCatalog.infer).
  def work_tags(draft)
    DomServis::WorkTagCatalog.infer(text: [draft[:service_type], draft[:description]].compact.join("\n"), address: draft[:address]).presence
  end

  def check_draft(draft, phones)
    check_phone(draft, phones)
    client = check_client(draft)
    add_check('warning', 'client_name', 'Имя клиента не найдено — спросите у клиента.') if draft[:client_name].blank?
    check_address(draft)
    add_check('warning', 'service_type', 'Не понятно, какие работы нужны, — укажите тип работ.') if draft[:service_type].blank?
    check_visit_date(draft)
    client
  end

  def check_phone(draft, phones)
    if draft[:client_phone].blank?
      add_check('error', 'client_phone', 'Телефон клиента не найден — без него заявку не создать.')
    elsif phones.size > 1
      add_check('warning', 'client_phone', "В тексте несколько номеров: #{phones.join(', ')}. Выбран #{draft[:client_phone]} — проверьте.")
    end
  end

  def check_address(draft)
    if draft[:address].blank?
      add_check('error', 'address', 'Адрес не найден — уточните у клиента.')
    elsif !draft[:address].match?(%r{\d})
      add_check('warning', 'address', 'В адресе нет номера дома.')
    end
  end

  def check_visit_date(draft)
    return if draft[:visit_date].blank? || Date.parse(draft[:visit_date]) >= today

    add_check('warning', 'visit_date', "Дата визита #{Date.parse(draft[:visit_date]).strftime('%d.%m.%Y')} уже прошла.")
  end

  # Looks the phone up among the clients and earlier jobs: a known client,
  # a phone shared by several clients, the last address, open jobs.
  def check_client(draft)
    phone = draft[:client_phone]
    return if phone.blank?

    users = DomServis::Dispatch::ClientResolver.users_with_phone(phone)
    jobs = jobs_for_phone(phone)
    check_users(draft, users)
    check_jobs(draft, jobs)
    return if users.empty? && jobs.empty?

    {
      name:         users.one? ? users.first.fullname : nil,
      jobs_count:   jobs.size,
      last_address: jobs.find { |job| job.address.present? }&.address,
    }
  end

  def check_users(draft, users)
    if users.empty?
      add_check('info', 'client_name', 'Новый клиент — он появится в базе, когда заявка будет создана.')
    elsif users.many?
      names = users.map { |user| "#{user.fullname} (##{user.id})" }.join(', ')
      add_check('error', 'client_phone', "Номер записан у нескольких клиентов: #{names}. Исправьте их карточки — иначе заявка не сохранится.")
    else
      known_client(draft, users.first)
    end
  end

  def known_client(draft, user)
    add_check('ok', 'client_name', "Клиент есть в базе: #{user.fullname}.")

    if draft[:client_name].blank?
      draft[:client_name] = user.fullname
    elsif !same_name?(draft[:client_name], user.fullname)
      add_check('warning', 'client_name', "В базе клиент записан как «#{user.fullname}», в тексте — «#{draft[:client_name]}».")
    end
  end

  def same_name?(left, right)
    left.downcase.split.intersect?(right.downcase.split)
  end

  def check_jobs(draft, jobs)
    last_address = jobs.find { |job| job.address.present? }&.address
    if last_address && normalized_address(last_address) != normalized_address(draft[:address])
      add_check('info', 'address', "Прошлый адрес клиента: #{last_address}.")
    end

    jobs.select { |job| OPEN_STATUSES.include?(job.status) }.first(3).each do |job|
      add_check('warning', nil, "У клиента уже есть открытая заявка № #{job.ticket&.number || job.job_code} (#{STATUS_LABELS[job.status]}): #{job.service_type}.")
    end
  end

  def normalized_address(value)
    value.to_s.downcase.gsub(%r{[^\p{L}\d]}, '')
  end

  # Jobs keep the phone as typed, so the database narrows them down by the
  # last ten digits and the exact normalization runs on these few.
  def jobs_for_phone(phone)
    DomServis::DispatchJob
      .where("RIGHT(REGEXP_REPLACE(COALESCE(client_phone, ''), '[^0-9]', '', 'g'), 10) = :tail", tail: phone.delete_prefix('+').last(10))
      .includes(:ticket)
      .reorder(created_at: :desc, id: :desc)
      .limit(50)
      .select { |job| DomServis::Dispatch::ClientResolver.normalize_phone(job.client_phone) == phone }
  end
end
