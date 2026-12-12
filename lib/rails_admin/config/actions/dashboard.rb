# frozen_string_literal: true

module RailsAdmin
  module Config
    module Actions
      class Dashboard < RailsAdmin::Config::Actions::Base
        RailsAdmin::Config::Actions.register(self)

        register_instance_option :root? do
          true
        end

        register_instance_option :breadcrumb_parent do
          nil
        end

        register_instance_option :auditing_versions_limit do
          100
        end

        register_instance_option :controller do
          proc do
            @history = @action.visible_history(@auditing_adapter&.latest(@action.auditing_versions_limit), @authorization_adapter) if @action.history?
            if @action.statistics?
              model_configs = RailsAdmin::Config.visible_models(controller: self)

              @abstract_models = model_configs.map(&:abstract_model)
              @most_recent_created = {}
              @count = {}
              @max = 0
              model_configs.each do |config|
                scope = @authorization_adapter&.query(:index, config.abstract_model)
                current_count = config.abstract_model.count({}, scope)
                @max = current_count > @max ? current_count : @max
                name = config.abstract_model.model.name
                @count[name] = current_count
                @most_recent_created[name] = config.last_created_at
              end
            end
            render @action.template_name, status: @status_code || :ok
          end
        end

        register_instance_option :route_fragment do
          ''
        end

        register_instance_option :link_icon do
          'fas fa-home'
        end

        register_instance_option :statistics? do
          true
        end

        register_instance_option :history? do
          true
        end

        # Only models whose every record the user may see the history of; the rest are left to history_index.
        def visible_history(entries, authorization_adapter)
          return if entries.nil?

          models = RailsAdmin::Config.visible_models(bindings).collect(&:abstract_model).select do |abstract_model|
            next false unless RailsAdmin::Config::Actions.find(:history_index, bindings.merge(abstract_model: abstract_model)).try(:authorized?)

            abstract_model.selects_all?(abstract_model.intersect(abstract_model.scoped, authorization_adapter&.query(:history, abstract_model)))
          end
          entries.select { |entry| models.any? { |abstract_model| abstract_model.model.name == entry.table } }
        end
      end
    end
  end
end
