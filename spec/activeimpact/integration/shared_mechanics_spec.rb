# frozen_string_literal: true

require "fileutils"
require "tmpdir"
require "activeimpact/changes"
require "activeimpact/verification"
require "activeimpact/verification/worktree_fingerprint"
require "activeimpact/integration/project_root"
require "activeimpact/integration/private_state_file"
require "activeimpact/integration/worktree_identity"
require "activeimpact/integration/codex/state_path"
require_relative "../../support/repository"

module ActiveImpact
  module Integration
    RSpec.describe "shared integration mechanics" do
      include_context "a Git project"

      before { @state_root = Dir.mktmpdir("activeimpact-shared-state-") }
      after { FileUtils.remove_entry(@state_root) }

      it "resolves nested paths to the Git worktree root" do
        nested = File.join(@root, "app", "models")
        FileUtils.mkdir_p(nested)

        expect(ProjectRoot.resolve(nested)).to eq(@root)
      end

      it "uses the same project and worktree identity as verification" do
        changes = Changes.new(root: @root, base: "HEAD")
        shared = WorktreeIdentity.for(changes)
        verification = Verification::WorktreeFingerprint.new(changes, targets: [], options: {}, policy: nil)

        expect([shared.project_id, shared.worktree_id]).to eq([verification.project_id, verification.worktree_id])
      end

      it "rejects relative paths that escape temporary storage" do
        file = PrivateStateFile.new(root: @root, relative_path: "../outside/state.json", temp_root: @state_root)

        expect(file.path).to be_nil
        expect(file.read.status).to eq(:unavailable)
      end
    end
  end
end

module ActiveImpact
  module Integration
    module Codex
      RSpec.describe "Codex state paths" do
        include_context "a Git project"

        before { @state_root = Dir.mktmpdir("activeimpact-codex-state-") }
        after { FileUtils.remove_entry(@state_root) }

        it "keeps session and task files in their scoped private layout" do
          project_id, worktree_id = "a" * 64, "b" * 64
          session = StatePath.for(project_id: project_id, worktree_id: worktree_id,
            scope_id: "session", namespace: :session)
          task = StatePath.for(project_id: project_id, worktree_id: worktree_id,
            scope_id: "session\0turn", namespace: :task)

          expect(session).to eq(File.join("activeimpact", "codex", "v1", project_id, worktree_id,
            "#{Digest::SHA256.hexdigest("session")}.json"))
          expect(task).to eq(File.join("activeimpact", "codex", "v1", project_id, worktree_id, "tasks",
            "#{Digest::SHA256.hexdigest("session\0turn")}.json"))
          expect(StatePath.for(project_id: "bad", worktree_id: worktree_id,
            scope_id: "session", namespace: :session)).to be_nil
          expect(StatePath.for(project_id: project_id, worktree_id: worktree_id,
            scope_id: "session", namespace: :other)).to be_nil
        end

        it "serializes concurrent state updates in private storage" do
          relative_path = StatePath.for(project_id: "a" * 64, worktree_id: "b" * 64,
            scope_id: "c" * 64, namespace: :session)
          file = PrivateStateFile.new(root: @root, relative_path: relative_path, temp_root: @state_root)
          expect(file.create("count" => 0)).to eq(:created)

          workers = Array.new(4) do
            Thread.new do
              8.times { file.update { |state| state.merge("count" => state.fetch("count") + 1) } }
            end
          end
          workers.each(&:join)
          record = file.read

          expect(record.state).to eq("count" => 32)
          expect(File.stat(file.path).mode & 0o777).to eq(0o600)
          expect(File.stat(File.dirname(file.path)).mode & 0o777).to eq(0o700)
        end
      end
    end
  end
end
