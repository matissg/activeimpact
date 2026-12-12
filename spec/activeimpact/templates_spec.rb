# frozen_string_literal: true

require "activeimpact/audit"
require_relative "../support/repository"

RSpec.describe ActiveImpact::Audit::Templates do
  include_context "a local project"

  def report
    ActiveImpact::Audit.new(@root).report
  end

  it "accepts layout yields and output blocks without shifting references or analyzing escaped examples" do
    write("app/models/item.rb", "class Item; end")
    write("app/views/layouts/application.html.erb", <<~ERB)
      <%# ignored
        Item.new %><%%= Item.new %>
      <%- if visible? -%>
        <%= wrap do %><%= yield :head %><% end %>
        <%== Item.new %><%= yield %>
      <% end %>
    ERB
    result = report
    expect(result[:warnings]).to be_empty
    expect(result[:edges]).to contain_exactly(hash_including(line: 5, target: "app/models/item.rb"))
    expect(result[:files].last[:methods]).to be_empty
  end

  it "keeps malformed tags, malformed Ruby and illegal top-level Ruby yields incomplete" do
    write("app/views/items/show.html.erb", "Hello\n<%= Item.new")
    write("app/views/items/edit.html.erb", "<% if visible? %>")
    write("app/models/broken.rb", "yield")
    result = report
    expect(result[:complete]).to be(false)
    expect(result[:files].map { |file| file[:classification] }).to eq([:incomplete] * 3)
    expect(result[:warnings].join).to include("unterminated ERB tag at line 2")
  end
end
