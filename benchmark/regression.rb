# frozen_string_literal: true

require_relative "regression/run"

exit ActiveImpactRegression::Run.new.call
