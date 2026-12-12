# frozen_string_literal: true

require "activeimpact/audit"
require_relative "../support/repository"

RSpec.describe ActiveImpact::Audit::Routes do
  include_context "a local project"

  def routes(source, *controllers)
    write("config/routes.rb", source)
    controllers.each { |name| write("app/controllers/#{name}_controller.rb") }
    result = ActiveImpact::Audit.new(@root).report
    @warnings = result[:warnings]
    result[:edges].select { |edge| edge[:kind] == :route }.map do |edge|
      edge[:target].delete_prefix("app/controllers/").delete_suffix("_controller.rb")
    end
  end

  it "nests module scopes independently of URL paths and resets absolute overrides" do
    source = <<~SOURCE
      scope "(:locale)" do
        namespace :staff, module: "admin" do
          scope module: :billing, path: "pay" do
            resources :invoices
            resources :plans, module: :api
            resource :category
            resource :login, controller: "/sessions"
            get "reports", to: "/reports#index"
          end
          root "dashboard#index"
        end
      end
      get "public/show"
    SOURCE
    expected = %w[admin/billing/invoices admin/billing/api/plans admin/billing/categories sessions reports admin/dashboard public]
    expect(routes(source, *expected, "invoices", "admin/billing/category")).to eq(expected)
    expect(@warnings).to be_empty
  end

  it "ignores empty resource wrappers and uncertain overrides while keeping explicit actions" do
    source = <<~SOURCE
      resources :parents, only: [] do
        resources :children
      end
      resources :orders, only: [] do
        post :confirm, on: :member
      end
      scope module: current_namespace do
        resources :private
      end
      resources :clients, controller: controller_name
      get "start", controller: "home", action: "show"
    SOURCE
    expect(routes(source, *%w[parents children orders private clients home])).to eq(%w[children orders home])
    expect(@warnings.size).to eq(2)
  end

  it "applies Devise controller overrides with only and skip filters" do
    source = <<~SOURCE
      devise_for :users, controllers: {sessions: "auth/sessions", passwords: "auth/passwords"}, skip: %i[passwords]
      devise_for :users, only: :registrations, controllers: {registrations: "signup", sessions: "login"}
    SOURCE
    expect(routes(source, *%w[auth/sessions auth/passwords signup login])).to eq(%w[auth/sessions signup])
  end
end
