# frozen_string_literal: true

module RailsAdmin
  module Config
    module Actions
      class HistoryIndex < RailsAdmin::Config::Actions::Base
        RailsAdmin::Config::Actions.register(self)

        register_instance_option :authorization_key do
          :history
        end

        register_instance_option :collection do
          true
        end

        register_instance_option :route_fragment do
          'history'
        end

        register_instance_option :controller do
          proc do
            @general = true
            objects = @abstract_model.intersect(@abstract_model.scoped, @authorization_adapter&.query(:history, @abstract_model))
            listing = [params[:query], params[:sort], params[:sort_reverse], params[:all], params[Kaminari.config.param_name]]
            # Destroyed records are out of any narrowed scope, so only a user who may see every record sees their history.
            @history =
              if @abstract_model.selects_all?(objects)
                @auditing_adapter&.listing_for_model(@abstract_model, *listing)
              elsif @auditing_adapter.respond_to?(:listing_for_objects)
                @auditing_adapter.listing_for_objects(@abstract_model, objects, *listing)
              elsif @auditing_adapter
                Rails.logger.warn("#{@auditing_adapter.class} cannot narrow the history to the user's authorization scope, so none is listed. Implement #listing_for_objects to list it.")
                nil
              end || []

            render @action.template_name
          end
        end

        register_instance_option :template_name do
          :history
        end

        register_instance_option :link_icon do
          'fas fa-book'
        end
      end
    end
  end
end
