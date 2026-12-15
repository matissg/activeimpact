# frozen_string_literal: true

require "digest"
require "json"

module ActiveImpactBenchmark
  class SourceDigest
    def self.call(root)
      paths = Dir.glob(File.join(root, "lib/**/*"), File::FNM_DOTMATCH).sort
      files = paths.filter_map do |path|
        next unless File.file?(path)
        stat = File.stat(path)
        [path.delete_prefix("#{root}/"), stat.mode & 0o777, Digest::SHA256.file(path).hexdigest]
      end
      Digest::SHA256.hexdigest(JSON.generate(files))
    end
  end
end
