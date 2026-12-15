# frozen_string_literal: true

require "activeimpact/cli"

RSpec.describe ActiveImpact::CLI do
  it "explains where commands run and when project code is executed" do
    expect { described_class.new.run(["--help"]) }
      .to output(/target project root.*Only verify runs project hooks or tests/m).to_stdout
  end
end
