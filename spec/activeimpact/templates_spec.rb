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

  it "distinguishes partials, action templates, layouts and directory sidecars" do
    write("config/routes.rb", "resources :orders")
    write("app/controllers/orders_controller.rb", <<~SOURCE)
      class OrdersController
        layout "shop"
        def show
          render template: "orders/details"
          render_to_string partial: "card"
        end
        def self.preview = nil
      end
    SOURCE
    write("app/views/layouts/shop.html.erb", "<%= yield %>")
    write("app/views/orders/details.html.erb", '<%= render "badge" %>')
    write("app/views/orders/_badge.html.erb", "<%= BadgeComponent.new %>")
    write("app/components/badge_component.rb", "class BadgeComponent; end")
    sidecar = "app/components/badge_component/badge_component.html.erb"
    write(sidecar)
    %w[_details _card card badge preview].each { |name| write("app/views/orders/#{name}.html.erb") }
    result = report
    paths = result[:files].select { |row| row[:classification] == :entrypoint_reachable }.map { |row| row[:path] }
    expect(paths).to include(sidecar, "app/views/layouts/shop.html.erb", "app/views/orders/_card.html.erb")
    %w[_details card badge preview].each { |name| expect(paths).not_to include("app/views/orders/#{name}.html.erb") }
  end
end
