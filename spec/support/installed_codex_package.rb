# frozen_string_literal: true

require "fileutils"
require "json"
require "open3"
require "rbconfig"
require "rubygems/package"
require "shellwords"
require "stringio"
require "tmpdir"

class IsolatedActiveImpactGem
  attr_reader :artifact, :environment, :gem_root, :gem_home, :temporary_root

  def initialize(source_root)
    @source_root = source_root
    @temporary_root = Dir.mktmpdir("activeimpact-installed-codex-")
    @gem_home = File.join(@temporary_root, "gem_home")
    FileUtils.mkdir_p(@gem_home, mode: 0o700)
    @environment = isolated_environment
    build_and_install
  rescue
    cleanup
    raise
  end

  def cleanup
    FileUtils.remove_entry(@temporary_root) if File.exist?(@temporary_root)
  end

  def files
    Gem::Package.new(@artifact).spec.files
  end

  private

  def isolated_environment
    inherited_bundle = ENV.keys.grep(/\ABUNDLE_/).to_h { |key| [key, nil] }
    inherited_bundle.merge("GEM_HOME" => @gem_home, "GEM_PATH" => [@gem_home, *Gem.path].join(File::PATH_SEPARATOR),
      "HOME" => @temporary_root,
      "BUNDLE_GEMFILE" => nil, "BUNDLE_LOCKFILE" => nil, "BUNDLE_APP_CONFIG" => File.join(@temporary_root, "bundle-config"),
      "BUNDLE_FROZEN" => nil, "BUNDLE_PATH" => nil, "RUBYOPT" => nil, "RUBYLIB" => nil,
      "TMPDIR" => @temporary_root, "TMP" => nil, "TEMP" => nil)
  end

  def build_and_install
    build_package
    run!(@environment, RbConfig.ruby, "-S", "gem", "install", "--local", "--ignore-dependencies",
      "--no-document", "--install-dir", @gem_home, @artifact)
    full_name = Gem::Package.new(@artifact).spec.full_name
    @gem_root = File.realpath(File.join(@gem_home, "gems", full_name))
  end

  def build_package
    previous_stdout = $stdout
    begin
      specification = Dir.chdir(@source_root) { Gem::Specification.load("activeimpact.gemspec") }
      @artifact = File.join(@temporary_root, specification.file_name)
      $stdout = StringIO.new
      Dir.chdir(@source_root) { Gem::Package.build(specification, false, false, @artifact) }
    ensure
      $stdout = previous_stdout
    end
  end

  def run!(*arguments, **options)
    output, error, status = Open3.capture3(*arguments, **options)
    raise "#{output}#{error}" unless status.success?
  end
end

class InstalledCodexConsumer
  attr_reader :hooks, :project, :state_root

  def initialize(installation)
    @installation = installation
    @project = File.join(installation.temporary_root, "consumer")
    @state_root = File.join(installation.temporary_root, "state")
    FileUtils.mkdir_p([@project, @state_root], mode: 0o700)
    prepare_consumer
  end

  def run_hook(event, payload)
    command = @hooks.fetch("hooks").fetch(event).first.fetch("hooks").first.fetch("command")
    Open3.capture3(hook_environment, "/bin/sh", "-eu", "-c", command,
      chdir: @project, stdin_data: JSON.generate(payload))
  end

  def verify(base, receipt)
    command = [RbConfig.ruby, "-S", "bundle", "exec", "activeimpact", "verify", "--impact", "--base", base,
      "--trusted-policy", "--receipt", receipt]
    Open3.capture3(project_environment, *command, chdir: @project)
  end

  def gem_loaded_path
    output, error, status = Open3.capture3(project_environment, RbConfig.ruby, "-S", "bundle", "exec", "ruby", "-e",
      'require "activeimpact"; print Gem.loaded_specs.fetch("activeimpact").full_gem_path', chdir: @project)
    raise "#{output}#{error}" unless status.success? && error.empty?
    output
  end

  def task_context(session, turn)
    output, error, status = run_hook("UserPromptSubmit", payload("UserPromptSubmit", session, turn))
    raise "#{output}#{error}" unless status.success? && error.empty?
    context = JSON.parse(output).dig("hookSpecificOutput", "additionalContext")
    context.match(/--impact --base ([0-9a-f]{40,64}) --trusted-policy --receipt (.+)\z/).captures
  end

  def payload(event, session, turn = nil, **fields)
    mode = (event == "SessionStart") ? "default" : "acceptEdits"
    {hook_event_name: event, permission_mode: mode, session_id: session, cwd: @project}
      .merge(turn ? {turn_id: turn} : {}).merge(fields)
  end

  def hook(event, session, turn = nil, **fields)
    run_hook(event, payload(event, session, turn, **fields))
  end

  def receipt_from(reason)
    reason.match(/--receipt ([^\s]+):\n/).captures.first
  end

  def gem_specs
    Dir.glob(File.join(@state_root, "activeimpact/codex/v1/**/*.json")).map { |path| JSON.parse(File.read(path)) }
  end

  def git_head
    output, error, status = Open3.capture3(@installation.environment, "git", "rev-parse", "HEAD", chdir: @project)
    raise error unless status.success?
    output.strip
  end

  def commit_dependency_lock
    git("add", "Gemfile", "Gemfile.lock")
    git("commit", "--quiet", "-m", "Offline dependency lock")
  end

  private

  def project_environment
    @installation.environment.merge("BUNDLE_GEMFILE" => File.join(@project, "Gemfile"), "TMPDIR" => @state_root)
  end

  def hook_environment
    @installation.environment.merge("BUNDLE_GEMFILE" => nil, "TMPDIR" => @state_root)
  end

  def prepare_consumer
    write_consumer_files
    run_bundle("install", "--local")
    install_from_readme
    copy_hooks_configuration
    commit_consumer
    @hooks = JSON.parse(File.read(File.join(@installation.gem_root, "examples/codex/v1/hooks.json")))
  end

  def write_consumer_files
    version = Gem::Package.new(@installation.artifact).spec.version
    rspec = Gem::Specification.find_by_name("rspec").version
    gemfile = "source \"https://rubygems.org\"\ngem \"activeimpact\", \"=#{version}\"\ngem \"rspec\", \"=#{rspec}\"\n"
    File.write(File.join(@project, "Gemfile"), gemfile)
    write_application_files
  end

  def write_application_files
    FileUtils.mkdir_p(File.join(@project, "lib"))
    File.write(File.join(@project, "lib/price.rb"), "module Price; def self.v; 1; end; end\n")
    File.write(File.join(@project, "lib/cart.rb"), "require_relative \"price\"\nmodule Cart; def self.total; Price.v * 2; end; end\n")
    write_specs
  end

  def write_specs
    FileUtils.mkdir_p(File.join(@project, "spec"))
    File.write(File.join(@project, "spec/price_spec.rb"), "require_relative \"../lib/price\"\nRSpec.describe Price do; it { expect(Price.v).to be_positive }; end\n")
    File.write(File.join(@project, "spec/cart_spec.rb"), "require_relative \"../lib/cart\"\nRSpec.describe Cart do; it { expect(Cart.total).to eq(2) }; end\n")
  end

  def run_bundle(*arguments)
    run!(project_environment, RbConfig.ruby, "-S", "bundle", *arguments, chdir: @project)
  end

  def install_from_readme
    readme = File.read(File.join(@installation.gem_root, "examples/codex/README.md"))
    script = readme.match(/   ```sh\n(.*?)\n   ```/m).captures.first.lines.map { |line| line.sub(/\A   /, "") }.join
    run!(@installation.environment.merge("BUNDLE_GEMFILE" => File.join(@project, "Gemfile")),
      "/bin/sh", "-eu", "-c", script, chdir: @project)
  end

  def copy_hooks_configuration
    source = File.join(@installation.gem_root, "examples/codex/v1/hooks.json")
    FileUtils.cp(source, File.join(@project, ".codex/hooks.json"))
  end

  def commit_consumer
    git("init", "--quiet", "-b", "main")
    git("config", "user.name", "Offline package test")
    git("config", "user.email", "offline@example.test")
    git("add", ".")
    git("commit", "--quiet", "-m", "Consumer baseline")
  end

  def git(*arguments)
    run!(@installation.environment, "git", *arguments, chdir: @project)
  end

  def run!(*arguments, **options)
    output, error, status = Open3.capture3(*arguments, **options)
    raise "#{output}#{error}" unless status.success?
  end
end

class MissingGemCodexHooks
  def initialize(installation, hooks)
    @installation, @hooks = installation, hooks
    @project = File.join(installation.temporary_root, "without-gem")
    @shim_path = File.join(installation.temporary_root, "missing-gem-bin")
    prepare_project
  end

  def run
    events.to_h { |event, payload| [event, run_hook(event, payload)] }
  end

  private

  def prepare_project
    FileUtils.mkdir_p([File.join(@project, ".codex/hooks"), @shim_path])
    scripts = Dir.glob(File.join(@installation.gem_root, "examples/codex/v1/activeimpact_*_v1.rb"))
    FileUtils.cp_r(scripts, File.join(@project, ".codex/hooks"))
    FileUtils.cp(File.join(@installation.gem_root, "examples/codex/v1/hooks.json"),
      File.join(@project, ".codex/hooks.json"))
    write_ruby_shim
    _output, error, status = Open3.capture3(@installation.environment, "git", "init", "--quiet", "-b", "main",
      chdir: @project)
    raise error unless status.success?
  end

  def write_ruby_shim
    shim = File.join(@shim_path, "ruby")
    File.write(shim, "#!/bin/sh\nexec #{RbConfig.ruby.shellescape} --disable-gems \"$@\"\n")
    FileUtils.chmod(0o700, shim)
  end

  def events
    session, turn = "missing-session", "missing-task"
    {"SessionStart" => {hook_event_name: "SessionStart", source: "startup", permission_mode: "default",
                        session_id: session, cwd: @project},
     "UserPromptSubmit" => task_payload(session, turn).merge(hook_event_name: "UserPromptSubmit"),
     "PermissionRequest" => task_payload(session, turn).merge(hook_event_name: "PermissionRequest", tool_name: "Bash"),
     "Stop" => task_payload(session, turn).merge(hook_event_name: "Stop", stop_hook_active: false),
     "Interrupt" => task_payload(session, turn).merge(hook_event_name: "Interrupt")}
  end

  def task_payload(session, turn)
    {permission_mode: "acceptEdits", session_id: session, turn_id: turn, cwd: @project}
  end

  def run_hook(event, payload)
    command = @hooks.fetch("hooks").fetch(event).first.fetch("hooks").first.fetch("command")
    env = @installation.environment.merge("PATH" => "#{@shim_path}:#{ENV.fetch("PATH")}")
    Open3.capture3(env, "/bin/sh", "-eu", "-c", command, chdir: @project, stdin_data: JSON.generate(payload))
  end
end
