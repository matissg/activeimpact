# frozen_string_literal: true

require "activeimpact/changes"
require "activeimpact/verification"
require "activeimpact/policy"
require_relative "../../support/repository"
require "securerandom"

RSpec.describe ActiveImpact::Verification::WorktreeFingerprint do
  include_context "a Git project"

  def changes(base, root: @root)
    ActiveImpact::Changes.new(root: root, base: base)
  end

  def fingerprint(changes, targets: [])
    policy = {path: ".activeimpact.yml", present: false, source_digest: "default",
              source: "worktree", limits: {method_limit: 15, type_limit: 150}}
    described_class.new(changes, targets: targets, options: {coverage: false}, policy: policy).capture
  end

  it "invalidates same-size edits without moving HEAD" do
    path = write("lib/value.rb", "VALUE = \"alpha\"\n")
    base = commit
    project = changes(base)
    before = fingerprint(project)
    original_size = File.size(path)
    write("lib/value.rb", "VALUE = \"bravo\"\n")
    after = fingerprint(project)

    expect(project.head).to eq(base)
    expect(File.size(path)).to eq(original_size)
    expect(after.identity_digest).not_to eq(before.identity_digest)
    expect(after.content_digest).not_to eq(before.content_digest)
  end

  it "keeps portable content identity across renames while binding the input paths" do
    write("lib/old.rb", "class Example; end\n")
    base = commit
    project = changes(base)
    before = fingerprint(project)
    git("mv", "lib/old.rb", "lib/new.rb")
    after = fingerprint(project)

    expect(after.content_digest).to eq(before.content_digest)
    expect(after.inputs_digest).not_to eq(before.inputs_digest)
    expect(after.deleted_count).to eq(1)
  end

  it "includes non-ignored untracked specs and excludes ignored reports" do
    write(".gitignore", "coverage/\n")
    write("lib/item.rb", "class Item; end\n")
    base = commit
    project = changes(base)
    before = fingerprint(project)
    write("coverage/report.json", "ignored output")

    expect(fingerprint(project).content_digest).to eq(before.content_digest)
    write("spec/untracked_spec.rb", "describe Item do; end\n")
    expect(fingerprint(project).content_digest).not_to eq(before.content_digest)
  end

  it "binds package-only files and discovers packages added after planning" do
    write("components/orders/package.yml", "enforce_dependencies: true\n")
    source = write("components/orders/app/models/price.rb", "class Price; VALUE = 1; end\n")
    base = commit
    project = changes(base)
    before = fingerprint(project)
    write("components/orders/app/models/price.rb", "class Price; VALUE = 2; end\n")
    edited = fingerprint(project)
    expect(edited.identity_digest).not_to eq(before.identity_digest)

    unplanned = write("packs/new/app/models/item.rb", "class Item; end\n")
    write("packs/new/spec/models/item_spec.rb", "RSpec.describe Item do; end\n")
    added = fingerprint(project)
    expect(added.identity_digest).not_to eq(edited.identity_digest)
    expect(added.content_digest).not_to eq(edited.content_digest)
    expect(File.exist?(unplanned)).to be(true)
    expect(File.exist?(source)).to be(true)
  end

  it "invalidates same-size changes in an unchanged component caller" do
    fixture = File.expand_path("../../../benchmark/fixtures/components", __dir__)
    FileUtils.cp_r("#{fixture}/.", @root)
    base = commit
    write("app/models/price.rb", "class Price\n  def self.value\n    2\n  end\nend\n")
    project = changes(base)
    before = fingerprint(project, targets: ["spec/models/price_spec.rb"])
    caller = File.join(@root, "components/orders/app/models/price_snapshot.rb")
    original_size = File.size(caller)
    File.write(caller, File.read(caller).sub("Price.value", "Price.total"))
    after = fingerprint(project, targets: ["spec/models/price_spec.rb"])

    expect(File.size(caller)).to eq(original_size)
    expect(project.paths).to eq(["app/models/price.rb"])
    expect(after.identity_digest).not_to eq(before.identity_digest)
    expect(after.head).to eq(base)
  end

  it "binds a component spec helper to the worktree identity" do
    write("components/orders/package.yml", "enforce_dependencies: true\n")
    helper = write("components/orders/spec/spec_helper.rb", "RSpec.configure { |config| config.order = :random }\n")
    write("components/orders/spec/services/total_spec.rb")
    base = commit
    project = changes(base)
    before = fingerprint(project)
    File.write(helper, "RSpec.configure { |config| config.order = :defined }\n")

    expect(fingerprint(project).identity_digest).not_to eq(before.identity_digest)
  end

  it "includes ignored local RSpec options and lockfiles" do
    write(".gitignore", ".rspec-local\ncoverage/\n")
    write(".rspec-local", "--tag alpha\n")
    write("Gemfile.lock", "DEPENDENCIES\n")
    base = commit
    project = changes(base)
    before = fingerprint(project)
    write(".rspec-local", "--tag bravo\n")
    changed_options = fingerprint(project)
    write("Gemfile.lock", "DEPENDENCIES\n\nrspec-core (3.13.7)\n")

    expect(changed_options.content_digest).not_to eq(before.content_digest)
    expect(fingerprint(project).content_digest).not_to eq(changed_options.content_digest)
  end

  it "marks symlinks and unreadable tracked inputs unknown" do
    path = write("lib/value.rb", "VALUE = 1\n")
    base = commit
    project = changes(base)
    external = File.join(@root, "outside.rb")
    File.write(external, "VALUE = 1\n")
    File.symlink(external, File.join(@root, "lib/linked.rb"))
    expect(fingerprint(project).complete).to be(false)

    File.delete(File.join(@root, "lib/linked.rb"))
    allow(File).to receive(:open).and_wrap_original do |original, target, *args, **kwargs, &block|
      raise Errno::EACCES, target if target == path
      original.call(target, *args, **kwargs, &block)
    end
    observation = fingerprint(project)
    expect(observation.complete).to be(false)
    expect(observation.identity_digest).to be_nil
  end

  it "keeps incomplete discovery explicit and binds selected targets, policy, and hooks" do
    write("lib/item.rb", "class Item; end\n")
    base = commit
    write("spec/item_spec.rb")
    executable = write("bin/quality", "#!/bin/sh\nexit 0\n")
    File.chmod(0o755, executable)
    project = changes(base)
    selected = described_class.new(project, targets: ["spec/item_spec.rb"], options: {coverage: false, impact: false},
      policy: {source_digest: "trusted-policy-a", limits: {method_limit: 15}}, hooks: {quality: "bin/quality"})
    first = selected.capture
    reordered = described_class.new(project, targets: ["spec/item_spec.rb"], options: {impact: false, coverage: false},
      policy: {limits: {method_limit: 15}, source_digest: "trusted-policy-a"}, hooks: {prepare: nil, quality: "bin/quality"}).capture
    other_target = described_class.new(project, targets: [], options: {coverage: false, impact: false},
      policy: {source_digest: "trusted-policy-a", limits: {method_limit: 15}}, hooks: {quality: "bin/quality"}).capture
    other_policy = described_class.new(project, targets: ["spec/item_spec.rb"], options: {coverage: false, impact: false},
      policy: {source_digest: "trusted-policy-b", limits: {method_limit: 15}}, hooks: {quality: "bin/quality"}).capture
    other_options = described_class.new(project, targets: ["spec/item_spec.rb"], options: {coverage: true, impact: false},
      policy: {source_digest: "trusted-policy-a", limits: {method_limit: 15}}, hooks: {quality: "bin/quality"}).capture
    write("bin/quality", "#!/bin/sh\nexit 1\n")
    changed_hook = selected.capture
    expect(first.identity_digest).to eq(reordered.identity_digest)
    expect(first.identity_digest).not_to eq(other_target.identity_digest)
    expect(first.identity_digest).not_to eq(other_policy.identity_digest)
    expect(first.identity_digest).not_to eq(other_options.identity_digest)
    File.chmod(0o644, executable)
    changed_mode = selected.capture
    expect(changed_mode.content_digest).to eq(changed_hook.content_digest)
    expect(changed_mode.inputs_digest).not_to eq(changed_hook.inputs_digest)
    expect(changed_mode.identity_digest).not_to eq(changed_hook.identity_digest)
    expect(first.identity_digest).not_to eq(changed_hook.identity_digest)

    allow(project).to receive(:input_paths).and_raise(ArgumentError, "git ls-files failed")
    incomplete = selected.capture
    expect(incomplete.complete).to be(false)
    expect(incomplete.identity_digest).to be_nil
  end

  it "marks a worktree policy unknown when it changes after being loaded" do
    write(".activeimpact.yml", "version: 1\nlimits:\n  method: 10\n")
    base = commit
    project = changes(base)
    policy = ActiveImpact::Policy.new(project)
    write(".activeimpact.yml", "version: 1\nlimits:\n  method: 11\n")
    evidence = {path: policy.path, present: policy.source_present, source_digest: policy.source_digest,
                source: "worktree", limits: policy.limits}

    observation = described_class.new(project, targets: [], options: {}, policy: evidence).capture

    expect(observation.complete).to be(false)
    expect(observation.identity_digest).to be_nil
  end

  it "marks a newly appearing default policy unknown after defaults were loaded" do
    base = commit
    project = changes(base)
    policy = ActiveImpact::Policy.new(project)
    write(".activeimpact.yml", "version: 1\nlimits:\n  method: 10\n")
    evidence = {path: policy.path, present: policy.source_present, source_digest: policy.source_digest,
                source: "worktree", limits: policy.limits}

    observation = described_class.new(project, targets: [], options: {}, policy: evidence).capture

    expect(observation.complete).to be(false)
    expect(observation.identity_digest).to be_nil
  end

  it "checks explicitly selected worktree policy against the loaded policy" do
    write("policy.yml", "version: 1\nlimits:\n  method: 10\n")
    base = commit
    project = changes(base)
    policy = ActiveImpact::Policy.new(project, path: "policy.yml")
    write("policy.yml", "version: 1\nlimits:\n  method: 11\n")
    evidence = {path: policy.path, present: policy.source_present, source_digest: policy.source_digest,
                source: "selected_file", limits: policy.limits}

    observation = described_class.new(project, targets: [], options: {}, policy: evidence).capture

    expect(observation.complete).to be(false)
    expect(observation.identity_digest).to be_nil
  end

  it "tracks executable changes to trusted hooks outside project inputs" do
    hook = write("quality", "#!/bin/sh\nexit 0\n")
    File.chmod(0o755, hook)
    base = commit
    project = changes(base)
    fingerprint = described_class.new(project, targets: [], options: {},
      policy: {present: false, source_digest: "default"}, hooks: {quality: hook})
    before = fingerprint.capture
    File.chmod(0o644, hook)
    after = fingerprint.capture

    expect(after.content_digest).to eq(before.content_digest)
    expect(after.inputs_digest).to eq(before.inputs_digest)
    expect(after.context_digest).not_to eq(before.context_digest)
    expect(after.identity_digest).not_to eq(before.identity_digest)
  end

  it "refuses to store freshness beneath a symlinked temporary directory inside the project" do
    link = File.join(@root, "temporary")
    File.symlink(@root, link)
    allow(Dir).to receive(:tmpdir).and_return(link)
    store = ActiveImpact::Verification::StateStore.new("project", "worktree", root: @root)

    expect(store.write(status: "current")).to be(false)
    expect(File).not_to exist(File.join(@root, "activeimpact"))
  end

  it "refuses a temporary path whose existing parent symlinks into the project" do
    temporary = Dir.mktmpdir("activeimpact-state-")
    File.symlink(@root, File.join(temporary, "activeimpact"))
    allow(Dir).to receive(:tmpdir).and_return(temporary)
    store = ActiveImpact::Verification::StateStore.new("project", "worktree", root: @root)

    expect(store.write(status: "current")).to be(false)
    expect(File).not_to exist(File.join(@root, "verification"))
  ensure
    FileUtils.remove_entry(temporary) if temporary && File.exist?(temporary)
  end

  it "limits a nested project fingerprint to paths inside that project" do
    write("shop/app/models/item.rb", "class Item; end\n")
    base = commit
    observation = fingerprint(changes(base, root: File.join(@root, "shop")))

    expect(observation.complete).to be(true)
    expect(observation.file_count).to eq(1)
  end

  it "keeps content identity portable across parallel worktrees" do
    write("lib/item.rb", "class Item; end\n")
    base = commit
    primary = fingerprint(changes(base))
    other_root = File.join(File.dirname(@root), "worktree-#{Process.pid}-#{SecureRandom.hex(4)}")
    _output, error, status = Open3.capture3("git", "worktree", "add", "--quiet", "--detach", other_root, base, chdir: @root)
    expect(status).to be_success, error

    secondary = fingerprint(changes(base, root: other_root))

    expect(secondary.content_digest).to eq(primary.content_digest)
    expect(secondary.identity_digest).to eq(primary.identity_digest)
    expect(secondary.project_id).to eq(primary.project_id)
    expect(secondary.worktree_id).not_to eq(primary.worktree_id)
  ensure
    system("git", "worktree", "remove", "--force", other_root, chdir: @root, out: File::NULL, err: File::NULL) if other_root
  end
end
