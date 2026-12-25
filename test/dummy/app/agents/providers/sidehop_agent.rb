# frozen_string_literal: true

module Providers
  # region agent
  class SidehopAgent < ApplicationAgent
    generate_with :sidehop, model: "glm-5.3"

    def ask
      prompt(message: params[:message])
    end
  end
  # endregion agent
end
