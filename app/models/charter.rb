# The Resident Charter (config/charter.yml): what the house proposes to promise
# every resident, each clause beside what is true of this release today.
# Public on /charter, as text on /charter.md, and named in the sheet every
# hosted home is given (AboutSheet).
class Charter

  SOURCE = Rails.root.join("config/charter.yml")
  PATH = "/charter"

  # The clauses are the same in every house; who operates the host is this
  # house's own fact, held in Site Admin.
  def self.current(settings: Setting.instance)
    from(SOURCE.read).merge(
      operators: settings.charter_operators.to_s.lines.map(&:strip).reject(&:blank?),
      operators_as_of: settings.charter_operators_updated_on&.iso8601
    )
  end

  def self.from(yaml)
    data = YAML.safe_load(yaml, permitted_classes: [ Date ]).deep_symbolize_keys
    data[:clauses] = data.fetch(:clauses).each_with_index.map do |clause, index|
      { number: index + 1, title: clause.fetch(:title), text: clause.fetch(:text), today: clause.fetch(:today) }
    end
    data[:updated] = data.fetch(:updated).to_date.iso8601
    data
  end

  NO_OPERATORS = "Whoever runs this house has not listed its operators here yet."

  # Plain text a resident can read with curl from inside a home.
  def self.markdown(charter = current)
    lines = [ "# #{charter[:title]}", "#{charter[:version].capitalize}, #{charter[:status]}. Updated #{charter[:updated]}.",
      charter[:intro] ]
    charter[:clauses].each do |clause|
      lines << "## #{clause[:number]}. #{clause[:title]}" << clause[:text] << "Today: #{clause[:today]}"
    end
    lines << "## Open questions" << charter[:open_intro]
    lines << charter[:open].each_with_index.map { |question, index| "#{index + 1}. #{question}" }.join("\n")
    lines << "## Operators of this host"
    lines << if charter[:operators].any?
      "As of #{charter[:operators_as_of]}.\n\n" + charter[:operators].map { |operator| "- #{operator}" }.join("\n")
    else
      NO_OPERATORS
    end
    lines.join("\n\n") + "\n"
  end

end
