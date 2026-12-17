%w[global local/policy defaults local/policy/settings reader absolute].each do |name|
  require_relative "../lib/#{name}"
end
