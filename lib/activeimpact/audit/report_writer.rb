# frozen_string_literal: true

require_relative "../presentation/report_writer"

module ActiveImpact
  class Audit
    ReportMarkdown = Presentation::Markdown
    ArchitectureSummary = Presentation::ArchitectureSummary
    ArchitectureComparisonSummary = Presentation::ArchitectureComparisonSummary
    ReportSummary = Presentation::ReportSummary
    ReportWriter = Presentation::ReportWriter
  end
end
