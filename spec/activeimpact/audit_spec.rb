# frozen_string_literal: true

require "json"
require "activeimpact/audit"
require "activeimpact/audit/report_writer"
require_relative "../support/repository"

RSpec.describe "Project audit" do
  include_context "a local project"

  def audit(*args)
    output, error, status = cli("audit", "--json", *args)
    expect(status).to be_success, error
    JSON.parse(output)
  end

  def rows(report)
    report.fetch("files").to_h { |row| [row.fetch("path"), row] }
  end

  it "indexes each source once for 30 domains and reuses the same evidence in all 120 reports" do
    names = Array.new(30) { |i| "Order#{i}" }
    names.each { |name| write("app/interactions/#{name}/submit.rb", "class #{name}; end") }
    write("spec/orders_spec.rb", names.map { |name| "#{name}.run!" }.join("\n"))
    write("app/assets/ignored.woff", "\x00")
    destination = File.join(@root, "results")
    expect(Prism).to receive(:parse).exactly(31).times.and_call_original
    report = ActiveImpact::Audit.new(@root).report
    ActiveImpact::Audit::ReportWriter.new(report).write(destination)
    expect(Dir.glob("app/interactions/*/*", base: destination).size).to eq(120)
    names.each_with_index do |name, i|
      usage = File.read(File.join(destination, "app/interactions/#{name}/usage.tsv"))
      expect(usage.lines.size).to eq(2)
      expect(usage).to include("spec/orders_spec.rb\t#{i + 1}\tcall\t#{name}")
    end
  end

  it "keeps console output bounded with or without a report directory" do
    40.times { |i| write("app/models/item_#{i}.rb", "class Item#{i}; end") }
    write("app/models/broken.rb", "class Broken")
    summary, error, status = cli("audit", "--output", "reports/run")
    expect(status).to be_success, error
    expect(summary.lines.size).to be <= 7
    expect(summary).to include("41 files", "Discovery incomplete", "warnings 1", "reports/run/summary.md")
    expect(summary).not_to include("item_39.rb", "broken.rb")
    expect(File.read(File.join(@root, "reports/run/summary.md"))).to include("broken.rb")
    expect(cli("audit").first.lines.size).to be <= 7
    expect(cli("audit", "--verbose").first).to include("app/models/item_39.rb", "broken.rb")
    expect(cli("audit", "--help").first).to include("--verbose")
  end

  it "only writes reports on request and does not overwrite previous runs" do
    write("app/models/customer.rb", "class Customer; end")
    before = Dir.glob("**/*", base: @root)
    report = audit
    expect(Dir.glob("**/*", base: @root)).to eq(before)
    expect(audit("--output", "reports/local")).to eq(report)
    file = File.join(@root, "reports/local/audit.json")
    expect(JSON.parse(File.read(file))).to eq(report)
    expect(cli("audit", "--output", "reports/local").last).not_to be_success
    expect(JSON.parse(File.read(file))).to eq(report)
  end

  it "traces routes, nested constants, cross-domain calls, jobs and cyclic references without booting the app" do
    write("config/environment.rb", 'raise "do not execute"')
    write("config/routes.rb", "namespace :admin do\n resources :orders\nend")
    write("app/controllers/admin/orders_controller.rb", <<~SOURCE)
      module Admin
        class OrdersController
          def show
            Checkout::Submit.run!
          end
        end
      end
    SOURCE
    write("app/interactions/checkout/submit.rb", "module Checkout; class Submit; def run; compose(Charge); end; end; end")
    write("app/interactions/checkout/charge.rb", "module Checkout; class Charge; def call; Submit.run; ::ConfirmJob.perform_later; end; end; end")
    write("app/interactions/other/charge.rb", "class Charge; end")
    write("app/jobs/confirm_job.rb", "class ConfirmJob; end")
    write("app/views/admin/orders/show.html.erb", '<%= render "summary" %>')
    write("app/views/admin/orders/_summary.html.erb", "<%= BadgeComponent.new %>")
    write("app/components/badge_component.rb", "class BadgeComponent; end")
    write("app/components/badge_component.html.erb", "<strong>new</strong>")
    report = audit
    inventory = rows(report)
    %w[app/interactions/checkout/charge.rb app/jobs/confirm_job.rb app/components/badge_component.html.erb].each do |path|
      expect(inventory.fetch(path).fetch("classification")).to eq("entrypoint_reachable")
    end
    expect(inventory.fetch("app/interactions/other/charge.rb").fetch("classification")).to eq("no_reference_in_scope")
    expect(report.fetch("edges")).to include(hash_including("kind" => "enqueue", "line" => 1, "target" => "app/jobs/confirm_job.rb"))
    expect(report.fetch("warnings")).to be_empty
  end

  it "traces extensionless Ruby scripts and local requires without executing them" do
    write("exe/run", "#!/usr/bin/env ruby\nrequire \"project\"\nraise 'do not execute'")
    write("bin/setup", "#!/bin/sh\nexit 1")
    write("lib/project.rb", 'require_relative "project/setup"')
    write("lib/project/setup.rb", "raise 'do not execute'")
    inventory = rows(audit)
    expect(inventory).not_to have_key("bin/setup")
    expect(inventory.fetch("lib/project/setup.rb").fetch("classification")).to eq("entrypoint_reachable")
  end

  it "separates specs, dynamic lookup, framework conventions and missing evidence" do
    write("app/models/customer.rb", "class Customer; end")
    write("app/models/unused.rb", "class Unused; end")
    write("app/models/discount.rb", "class Discount; end")
    write("app/helpers/billing_helper.rb", "module BillingHelper; end")
    write("app/views/devise/passwords/new.html.erb")
    write("lib/tasks/reports.rake", "task :reports do; end")
    write("spec/order_spec.rb", "Customer.new")
    write("app/services/invoice.rb", '# Unused.new
      "Unused"; "Discount".safe_constantize; key.constantize')
    report = audit
    inventory = rows(report)
    expect(inventory.fetch("app/models/unused.rb").fetch("classification")).to eq("no_reference_in_scope")
    expect(inventory.fetch("app/models/customer.rb").fetch("classification")).to eq("spec_only")
    expect(inventory.fetch("app/models/discount.rb").fetch("classification")).to eq("dynamic_only")
    expect(inventory.fetch("app/helpers/billing_helper.rb").fetch("classification")).to eq("framework_convention")
    expect(inventory.fetch("lib/tasks/reports.rake").fetch("classification")).to eq("framework_convention")
    expect(inventory.fetch("app/views/devise/passwords/new.html.erb").fetch("classification")).to eq("framework_convention")
    expect(report.fetch("warnings").join).to include("app/services/invoice.rb:2")
    expect(report.fetch("limitations").join).to include("manual review")
  end

  it "reports incomplete discovery, skips binary assets and avoids suggesting removal" do
    write("app/assets/fonts/type.woff2", "\xff\x00")
    write("app/models/broken.rb", "class Broken")
    write("app/models/fine.rb", "class Fine; end")
    report = audit
    expect(rows(report).keys).to eq(%w[app/models/broken.rb app/models/fine.rb])
    expect(rows(report).fetch("app/models/broken.rb").fetch("classification")).to eq("incomplete")
    expect(report.fetch("warnings").size).to eq(1)
    expect(report.fetch("warnings").first).to include("broken.rb")
    expect(report.fetch("complete")).to be(false)
    expect(report.to_s).not_to include("safe_to_delete", "high_confidence_unreachable")
  end

  it "finds identical nontrivial method bodies, counts decisions and records effect evidence" do
    %w[Invoice Quote].each do |name|
      write("app/services/#{name.downcase}.rb", <<~SOURCE)
        class #{name}
          def submit
            return if missing? || paused?
            save!
            true
          end
        end
      SOURCE
    end
    report = audit
    expect(report.fetch("duplicates")).to eq([["app/services/invoice.rb:2", "app/services/quote.rb:2"]])
    expect(report.fetch("files").first.fetch("methods").first).to include("decisions" => 2, "name" => "Invoice#submit")
    expect(report.fetch("files").first.fetch("effects")).to include("write")
  end
end
