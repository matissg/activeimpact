# frozen_string_literal: true

require "bundler"
require "json"
require "activeimpact/changes"
require "activeimpact/verification/scope"
require_relative "../../support/repository"

RSpec.describe "Project verification" do
  include_context "a Git project"

  def plan(*args)
    output, error, status = cli("plan", "--json", *args)
    expect(status).to be_success, error
    JSON.parse(output)
  end

  def executable(path, commands)
    File.chmod(0o755, write(path, "#!/bin/sh\n#{commands}\n"))
  end

  def verify(*args, bundle: 'printf "%s\\n" "$@" >> steps')
    executable("bin/bundle", bundle)
    Bundler.with_unbundled_env do
      cli("verify", *args, env: {"PATH" => "#{@root}/bin:#{ENV.fetch("PATH")}"})
    end
  end

  def steps
    File.readlines(File.join(@root, "steps"), chomp: true)
  end

  def ruby_verify(root_mode:, runner_status: 0, targets: ["spec/services/ordinary_spec.rb"], quality: nil, quality_status: 0)
    executable("bin/bundle", 'exit "$RUNNER_STATUS"')
    executable("bin/quality", 'exit "$QUALITY_STATUS"')
    code = <<~RUBY
      root = ENV.fetch("ROOT_MODE") == "relative" ? "." : Dir.pwd
      changes = Struct.new(:root, :base).new(root, "ref")
      plan = Struct.new(:targets).new(JSON.parse(ENV.fetch("TARGETS")))
      result = ActiveImpact::Verification.new(changes, plan, quality: ENV["QUALITY"]).run
      puts "RETURN=\#{result.inspect}"
      puts "AFTER_CALL"
    RUBY
    lib = File.expand_path("../../../lib", __dir__)
    env = {"PATH" => "#{@root}/bin:#{ENV.fetch("PATH")}", "ROOT_MODE" => root_mode,
           "RUNNER_STATUS" => runner_status.to_s, "QUALITY_STATUS" => quality_status.to_s,
           "TARGETS" => JSON.generate(targets), "QUALITY" => quality}
    Bundler.with_unbundled_env do
      Open3.capture3(env, RbConfig.ruby, "-I#{lib}", "-ractiveimpact/verification", "-e", code, chdir: @root)
    end
  end

  it "combines committed, staged, unstaged and untracked paths relative to a nested project" do
    write("outside/spec/irrelevant_spec.rb")
    write("shop/app/models/order.rb")
    write("shop/spec/models/order_spec.rb")
    write("shop/spec/components/tile_component_spec.rb")
    write("shop/spec/requests/admin/orders_spec.rb")
    write("shop/spec/lib/tools/export_spec.rb")
    write("shop/spec/models/unrelated_spec.rb")
    base = commit
    git("update-ref", "refs/remotes/origin/main", base)
    write("shop/app/components/tile_component.html.erb")
    commit
    write("shop/app/controllers/admin/orders_controller.rb")
    git("add", ".")
    write("shop/app/models/order.rb", "class Order; end")
    write("shop/lib/tools/export.rb")
    write("shop/spec/system/cart_spec.rb")
    write("outside/spec/new_spec.rb")
    @root = File.join(@root, "shop")
    result = plan
    expect(result.fetch("schema_version")).to eq(1)
    expect(result.fetch("base")).to eq(base)
    expect(result.fetch("targets")).to eq(%w[spec/components/tile_component_spec.rb spec/lib/tools/export_spec.rb
      spec/models/order_spec.rb spec/requests/admin/orders_spec.rb spec/system/cart_spec.rb])
    expect(result.fetch("unmapped")).to be_empty
  end

  it "maps views, deleted files and conventional app directories without redundant targets" do
    write("spec/requests/admin/orders/index_spec.rb")
    write("spec/requests/admin/other_spec.rb")
    write("spec/jobs/notify_spec.rb")
    write("spec/services/ship_spec.rb")
    write("spec/policies/check_spec.rb")
    source = write("app/services/ship.rb")
    commit
    File.delete(source)
    write("app/views/admin/orders/index.html.erb")
    write("app/jobs/notify.rb")
    write("app/policies/check.rb")
    write("app/models/uncovered.rb")
    write("spec/jobs/notify_spec.rb", "# changed")
    result = plan
    expect(result.fetch("targets")).to eq(%w[spec/jobs/notify_spec.rb spec/policies/check_spec.rb
      spec/requests/admin/orders/index_spec.rb spec/services/ship_spec.rb])
    expect(result.fetch("unmapped")).to eq(["app/models/uncovered.rb"])
  end

  it "passes paths as separate arguments after quality and system preparation" do
    %w[spec/rails_helper.rb spec/support/browser_spec.rb spec/factories/item_spec.rb spec/fixtures/data_spec.rb].each { |p| write(p) }
    write("spec/system/a file_spec.rb")
    write("spec/models/line\nbreak_spec.rb")
    executable("bin/quality", 'echo "$ACTIVEIMPACT_BASE" >> steps')
    executable("bin/prepare", "echo prepared >> steps")
    output, error, status = verify("--quality", "bin/quality", "--prepare", "bin/prepare")
    expect(status).to be_success, output + error
    expect(File.read(File.join(@root, "steps"))).to eq("#{git("rev-parse", "HEAD")}\nprepared\nexec\nrspec\nspec/models/line\nbreak_spec.rb\nspec/system/a file_spec.rb\n")
  end

  it "does not run preparation or fall back to the full suite when the plan is empty" do
    executable("bin/prepare", "exit 12")
    write("spec/support/helper.rb")
    output, error, status = verify("--prepare", "bin/prepare")
    expect(status).to be_success, error
    expect(output).to include("No spec targets")
    expect(File).not_to exist(File.join(@root, "steps"))
  end

  it "enables recursive coverage only on request and propagates the RSpec result" do
    write("app/models/shop/order.rb")
    write("spec/models/shop/order_spec.rb")
    script = 'echo "$COVERAGE $COVERAGE_SNIPPETS $COVERAGE_ONLY" >> steps; exit 9'
    expect(verify("--coverage", bundle: script).last.exitstatus).to eq(9)
    write("spec/requests/orders_spec.rb")
    expect(verify("--coverage", bundle: script).last.exitstatus).to eq(9)
    expect(steps).to eq(["1 1 #{@root}/app/models/**/*", "1 1 #{@root}/app/**/*"])
  end

  it "scopes coverage to services when service specs are the only targets" do
    write("app/services/orders/submit.rb")
    write("spec/services/orders/submit_spec.rb")
    script = 'echo "$COVERAGE $COVERAGE_SNIPPETS $COVERAGE_ONLY" >> steps; exit 9'

    expect(verify("--coverage", bundle: script).last.exitstatus).to eq(9)
    expect(steps).to eq(["1 1 #{@root}/app/services/**/*"])
  end

  it "includes indirect callers only when impact analysis is requested" do
    write("spec/orders/billing_spec.rb", "Service.call")
    write("app/services/service.rb", "class Service; def call; Account.find; end; end")
    commit
    write("app/models/account.rb", "class Account; end")
    expect(verify.last).to be_success
    expect(File).not_to exist(File.join(@root, "steps"))
    expect(verify("--impact").last).to be_success
    expect(steps).to eq(%w[exec rspec spec/orders/billing_spec.rb])
  end

  it "counts overlapping fallback causes separately from unique selected specs" do
    25.times { |index| write("spec/services/fallback_#{index}_spec.rb", "") }
    write("app/services/first.rb", "class First; end\n")
    write("app/services/second.rb", "class Second; end\n")
    commit
    write("app/services/first.rb", "class First; def call; true; end; end\n")
    write("app/services/second.rb", "class Second; def call; true; end; end\n")

    result = plan
    expect(result).to include("selected_count" => 25, "eligible_spec_count" => 25,
      "direct_count" => 25, "additional_count" => 0, "near_full" => true, "fallback_count" => 2,
      "overlap_count" => 25)
    expect(result.fetch("targets").size).to eq(25)
    expect(result.fetch("fallback_causes").map { |cause| cause.fetch("raw_match_count") }).to eq([25, 25])
    expect(result.fetch("fallback_causes").map { |cause| cause.fetch("unique_contribution") }).to eq([25, 0])
  end

  it "applies the 80 percent recommendation boundary only with at least 20 eligible specs" do
    expect(plan).to include("selected_count" => 0, "eligible_spec_count" => 0,
      "recommendation" => {"action" => "manual_review", "reason_codes" => ["no_targets"]})
    19.times { |index| write("spec/models/item_#{index}_spec.rb", "baseline\n") }
    expect(plan).to include("selected_count" => 19, "eligible_spec_count" => 19, "near_full" => false,
      "recommendation" => {"action" => "selected_targets", "reason_codes" => []})
    write("spec/models/item_19_spec.rb", "baseline\n")
    commit
    16.times { |index| write("spec/models/item_#{index}_spec.rb", "changed\n") }
    expect(plan).to include("selected_count" => 16, "eligible_spec_count" => 20, "near_full" => true,
      "recommendation" => {"action" => "full_suite", "reason_codes" => ["near_full"]})
    write(".rspec", "# changed options\n")
    expected = {"action" => "full_suite", "reason_codes" => %w[shared_setup near_full]}
    expect(plan.fetch("recommendation")).to eq(expected)
    expect(plan("--summary").fetch("recommendation")).to eq(expected)
    %w[text markdown].each do |format|
      output, error, status = cli("impact", "--format", format)
      expect(status).to be_success, error
      expect(output).to include("Run the full RSpec suite.", "Shared setup files changed; see the listed setup reasons.",
        "Selection reaches at least 80% with 20 or more eligible spec files.")
    end
    commit
    15.times { |index| write("spec/models/item_#{index}_spec.rb", "changed again\n") }
    expect(plan).to include("selected_count" => 15, "eligible_spec_count" => 20, "near_full" => false,
      "recommendation" => {"action" => "selected_targets", "reason_codes" => []})
  end

  it "resolves literal local .rspec requires and does not treat an unloaded support file as global" do
    write(".rspec", "# --require ./spec/commented_helper\n--require ./spec/metrics_helper\n--require=rails_helper\n-r spec_helper\n")
    write("spec/metrics_helper.rb", "METRICS = true\n")
    write("spec/commented_helper.rb", "COMMENTED = true\n")
    write("spec/rails_helper.rb", "")
    write("spec/spec_helper.rb", "")
    write("spec/support/unloaded.rb", "")
    scope = ActiveImpact::Verification::Scope.new(root: @root,
      paths: %w[spec/commented_helper.rb spec/metrics_helper.rb spec/support/unloaded.rb]).to_h

    helper = scope.fetch(:changes).find { |item| item[:path] == "spec/metrics_helper.rb" }
    support = scope.fetch(:changes).find { |item| item[:path] == "spec/support/unloaded.rb" }
    expect(helper).to include(kind: "rspec_require", certainty: "global")
    expect(scope.fetch(:changes).map { |item| item[:path] }).not_to include("spec/commented_helper.rb")
    expect(support).to include(kind: "spec_support", certainty: "potential")
    expect(scope.fetch(:recommend_full_suite)).to be(true)
    expect(ActiveImpact::Verification::Scope.new(root: @root, paths: ["spec/support/unloaded.rb"]).to_h.fetch(:recommend_full_suite)).to be(false)
  end

  it "keeps deleted local requirements and respects explicitly relative features" do
    write(".rspec", "--require ./spec/metrics_helper\n--require=metrics_helper.rb\n-r ./lib/setup\n--require 'other setup'\n--require external-gem\n")
    helpers = [write("spec/metrics_helper.rb"), write("lib/setup.rb"), write("spec/other setup.rb")]
    write("spec/lib/setup.rb")
    commit
    helpers.each { |path| File.delete(path) }
    write("spec/lib/setup.rb", "# unrelated to an explicitly relative require")
    result = plan
    scope = result.fetch("verification_scope")
    expect(scope.fetch("changes")).to contain_exactly(
      hash_including("path" => "spec/metrics_helper.rb", "kind" => "rspec_require", "reason" => a_string_including("missing")),
      hash_including("path" => "lib/setup.rb", "kind" => "rspec_require", "reason" => a_string_including("missing")),
      hash_including("path" => "spec/other setup.rb", "kind" => "rspec_require", "reason" => a_string_including("missing"))
    )
    expect(scope.fetch("limitations")).to be_empty
    expect(result.fetch("recommendation")).to eq("action" => "full_suite",
      "reason_codes" => %w[shared_setup unmapped_sources no_targets])
  end

  [
    [nil, "spec/factories/order_spec.rb"],
    ["spec/factories/order.rb", nil],
    ["spec/support/order.rb", "spec/factories/nested/order.rb"],
    ["components/orders/spec/factories/nested/order.rb", "components/orders/spec/support/order.rb"]
  ].each do |before, after|
    it "requires the suite for a factory change from #{before.inspect} to #{after.inspect}" do
      write("components/orders/spec/services/other_spec.rb")
      source = write(before, "def amount = 9\n") if before
      commit
      if before && after
        FileUtils.mkdir_p(File.dirname(File.join(@root, after)))
        git("mv", before, after)
      elsif before
        File.delete(source)
      else
        write(after)
      end

      factory = [before, after].compact.find { |path| path.include?("/factories/") }
      result = plan
      expect(result).to include("targets" => [], "eligible_spec_count" => 1,
        "recommendation" => {"action" => "full_suite", "reason_codes" => %w[shared_setup no_targets]})
      expect(result.dig("verification_scope", "changes")).to include(hash_including("path" => factory, "kind" => "spec_factory"))
      expect(result.fetch("exclusions")).to include(hash_including("path" => factory))
    end
  end

  it "keeps non-Ruby factory files and similarly named directories out of shared setup" do
    write("spec/order_spec.rb")
    write("spec/factories/data.json")
    write("spec/factories_archive/order.rb")
    expect(plan).to include("targets" => ["spec/order_spec.rb"],
      "recommendation" => {"action" => "selected_targets", "reason_codes" => []})
  end

  it "reports an explicit RSpec require ahead of the factory convention" do
    write(".rspec", "--require factories/order\n")
    write("spec/factories/order.rb")
    commit
    write("spec/factories/order.rb", "# revised\n")
    expect(plan.dig("verification_scope", "changes")).to contain_exactly(hash_including(
      "path" => "spec/factories/order.rb", "kind" => "rspec_require", "certainty" => "global"
    ))
  end

  it "recommends the full suite when a component spec helper changes" do
    helper = "components/orders/spec/spec_helper.rb"
    write("components/orders/spec/services/total_spec.rb")
    write(helper, "RSpec.configure { |config| config.order = :random }\n")
    commit
    write(helper, "RSpec.configure { |config| config.order = :defined }\n")

    result = plan

    expect(result.dig("recommendation", "action")).to eq("full_suite")
    expect(result.dig("recommendation", "reason_codes")).to include("shared_setup")
  end

  it "distinguishes stale and updated require options after a rename" do
    write(".rspec", "--require old_setup\n")
    write("spec/old_setup.rb", "READY = true\n")
    commit
    git("mv", "spec/old_setup.rb", "spec/new_setup.rb")
    stale = plan.dig("verification_scope", "changes")
    expect(stale).to contain_exactly(hash_including("path" => "spec/old_setup.rb", "reason" => a_string_including("missing")))

    write(".rspec", "-rnew_setup\n")
    updated = plan.dig("verification_scope", "changes")
    expect(updated).to include(
      hash_including("path" => "spec/old_setup.rb", "reason" => a_string_including("baseline")),
      hash_including("path" => "spec/new_setup.rb", "reason" => a_string_including("current"))
    )
    expect(updated.map { |row| row.fetch("reason") }.join).not_to include("missing")
  end

  it "tracks both paths when a bare feature moves between default load directories" do
    write(".rspec", "--require setup_metrics\n")
    write("spec/setup_metrics.rb", "READY = true\n")
    commit
    FileUtils.mkdir_p(File.join(@root, "lib"))
    git("mv", "spec/setup_metrics.rb", "lib/setup_metrics.rb")

    expect(plan.dig("verification_scope", "changes")).to contain_exactly(
      hash_including("path" => "spec/setup_metrics.rb", "reason" => a_string_including("baseline")),
      hash_including("path" => "lib/setup_metrics.rb", "reason" => a_string_including("current"))
    )
  end

  it "reports competing local files without guessing a global require" do
    write(".rspec", "-r shared\n")
    paths = %w[lib/shared.rb spec/shared.rb]
    paths.each { |path| write(path) }
    scope = ActiveImpact::Verification::Scope.new(root: @root, paths: paths).to_h
    expect(scope.fetch(:limitations).join).to include("ambiguous")
    expect(scope.fetch(:changes)).to be_empty
  end

  it "reports ambiguous .rspec requires without evaluating command substitutions" do
    write(".rspec", "--require $(touch should_not_exist)\n")
    scope = ActiveImpact::Verification::Scope.new(root: @root, paths: [".rspec"]).to_h

    expect(scope.fetch(:limitations).join).to include("dynamic or unsafe")
    expect(scope.fetch(:recommend_full_suite)).to be(true)
    expect(File).not_to exist(File.join(@root, "should_not_exist"))
  end

  it "does not follow a .rspec symlink outside the project root" do
    outside = Dir.mktmpdir
    File.write(File.join(outside, "rspec-options"), "--require ./spec/private_helper\n")
    File.symlink(File.join(outside, "rspec-options"), File.join(@root, ".rspec"))
    scope = ActiveImpact::Verification::Scope.new(root: @root, paths: [".rspec"]).to_h

    expect(scope.fetch(:limitations).join).to include("resolves outside the project")
    expect(scope.fetch(:changes).map { |item| item[:kind] }).not_to include("rspec_require")
  ensure
    FileUtils.remove_entry(outside) if outside && File.exist?(outside)
  end

  it "recommends the full suite before an empty plan skips RSpec for a globally loaded helper" do
    write(".rspec", "--require ./spec/metrics_helper\n")
    write("spec/metrics_helper.rb", "METRICS = true\n")
    commit
    write("spec/metrics_helper.rb", "METRICS = false\n")

    output, error, status = verify
    expect(status).to be_success, error
    expect(output).to include("Run the full RSpec suite.", "Shared setup files changed; see the listed setup reasons.",
      "spec/metrics_helper.rb", "No spec targets found. RSpec skipped.")
    expect(File).not_to exist(File.join(@root, "steps"))
  end

  it "escapes paths in Markdown and rejects contradictory output formats" do
    path = "spec/models/line|`<tag>\nbreak_spec.rb"
    write(path, "baseline\n")
    commit
    write(path, "changed\n")
    output, error, status = cli("impact", "--format", "markdown", "--explain")
    expect(status).to be_success, error
    expect(output).to include("&#124;", "&#96;", "&lt;tag&gt;", "&#10;")
    expect(output).not_to include("<tag>", path)
    expect(output).to include("Static caller analysis; no tests are run.",
      "- Selected specs:\n  - spec/models/line&#124;&#96;&lt;tag&gt;&#10;break&#95;spec.rb")
    _output, error, status = cli("impact", "--format", "markdown", "--json")
    expect(status).not_to be_success
    expect(error).to include("cannot be combined")
  end

  it "preserves the Ruby verification process contract for legacy callers" do
    write("spec/services/ordinary_spec.rb")
    %w[relative absolute].each do |root_mode|
      output, error, status = ruby_verify(root_mode: root_mode)
      expect(status).to be_success, output + error
      expect(output).to include("RETURN=nil", "AFTER_CALL")
      expect(error).to be_empty

      output, error, status = ruby_verify(root_mode: root_mode, runner_status: 23)
      expect(status.exitstatus).to eq(23), output + error
      expect(output).not_to include("AFTER_CALL")
    end

    output, error, status = ruby_verify(root_mode: "relative", targets: [])
    expect(status).to be_success, output + error
    expect(output).to include("No spec targets found", "RETURN=nil", "AFTER_CALL")

    output, error, status = ruby_verify(root_mode: "absolute", quality: "bin/quality", quality_status: 9)
    expect(status.exitstatus).to eq(9), output + error
    expect(output).not_to include("AFTER_CALL")
    expect(error).to include("Failed to run bin/quality")
  end

  it "rechecks targets after preparation and skips execution if a spec was removed or redirected" do
    path = "spec/system/account_spec.rb"
    write(path)
    Dir.mktmpdir do |outside|
      File.write(File.join(outside, "external_spec.rb"), "# benign outside fixture")
      executable("bin/prepare", "echo prepared >> steps; rm #{path}; ln -s #{outside}/external_spec.rb #{path}")
      output, error, status = verify("--prepare", "bin/prepare")
      expect(status).not_to be_success
      expect(output).to include("Recommendation: Review the listed inventory gaps and unsupported executable paths before relying on selected specs.")
      expect(error).to include("no longer point to regular project spec files", path)
      expect(steps).to eq(["prepared"])
    end
  end

  it "excludes linked and special spec entries from fallback counts and execution" do
    Dir.mktmpdir do |outside|
      external = File.join(outside, "external_spec.rb")
      File.write(external, "# benign outside fixture")
      write("app/services/account.rb", "class Account; end")
      write("spec/services/ordinary_spec.rb")
      File.symlink(external, File.join(@root, "spec/services/linked_spec.rb"))
      File.symlink(File.join(outside, "missing"), File.join(@root, "spec/services/broken_spec.rb"))
      File.symlink(outside, File.join(@root, "spec/services/nested"))
      File.mkfifo(File.join(@root, "spec/services/pipe_spec.rb"))
      result = plan
      expect(result).to include("eligible_spec_count" => 1, "targets" => ["spec/services/ordinary_spec.rb"])
      expect(result.fetch("fallback_causes").first).to include("raw_match_count" => 1)
      expect(verify.last).to be_success
      expect(steps).to eq(%w[exec rspec spec/services/ordinary_spec.rb])
    end
  end

  it "stops before RSpec on size and quality failures and returns the failing exit status" do
    write("spec/system/test_spec.rb")
    executable("bin/quality", "echo failed >> steps; exit 7")
    source = write("lib/large.rb", "def large\n#{"one\n" * 16}end\n")
    output, error, status = verify("--quality", "bin/quality")
    expect(status).not_to be_success
    expect(output).not_to include("Recommended next step")
    expect(error).not_to be_empty
    expect(File).not_to exist(File.join(@root, "steps"))
    File.delete(source)
    expect(verify("--quality", "bin/quality").last.exitstatus).to eq(7)
    expect(steps).to eq(["failed"])
  end

  it "records separate start and finish observations outside the project when verification inputs move" do
    source = write("lib/account.rb", "class Account; end\n")
    write("spec/models/account_spec.rb")
    commit
    write("lib/account.rb", "class Account; def run; true; end; end\n")
    executable("bin/quality", "printf '%s\\n' 'class Account; def run; false; end; end' > lib/account.rb")
    changes = ActiveImpact::Changes.new(root: @root)
    fingerprint = ActiveImpact::Verification::WorktreeFingerprint.new(changes, targets: [], options: {},
      policy: {present: false, source_digest: "default"})
    state = ActiveImpact::Verification::StateStore.new(fingerprint.project_id, fingerprint.worktree_id, root: @root)

    output, error, status = verify("--quality", "bin/quality")

    expect(status).to be_success, output + error
    evidence = JSON.parse(File.read(state.path))
    expect(File.expand_path(state.path)).not_to start_with("#{@root}/")
    expect(evidence.fetch("status")).to eq("stale")
    expect(evidence.fetch("start").fetch("identity_digest")).not_to eq(evidence.fetch("finish").fetch("identity_digest"))
    expect(evidence.fetch("start").fetch("complete")).to be(true)
    expect(evidence.fetch("finish").fetch("complete")).to be(true)
    expect(File.read(state.path)).not_to include(@root)
    expect(File.read(state.path)).not_to include("class Account")
  ensure
    FileUtils.rm_rf(File.dirname(state.path)) if state&.path
    File.write(source, "class Account; end\n") if source && File.exist?(source)
  end
end
