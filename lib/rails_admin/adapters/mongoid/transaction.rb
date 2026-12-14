# frozen_string_literal: true

module RailsAdmin
  module Adapters
    module Mongoid
      module Transaction
        # Raised before the block runs, where the deployment has no transactions.
        # Mongoid 8 has no errors of its own for these and lets the driver's through.
        NOT_SUPPORTED = %w[
          Mongoid::Errors::TransactionsNotSupported
          Mongoid::Errors::SessionsNotSupported
          Mongoid::Errors::InvalidSessionUse
          Mongo::Error::TransactionsNotSupported
        ].freeze

        class << self
          # Yields once, and answers what the block does; a falsy answer aborts.
          # Where no transaction can be started the block runs without one, and in a
          # session the application has started it runs in that, as Mongoid ends the
          # outer session when refusing to nest one.
          def run(model)
            return yield if model.send(:_session)

            started = false
            body = lambda do
              started = true
              yield
            end
            model.respond_to?(:transaction) ? with_transaction(model, body) : with_session(model, body)
          rescue StandardError => e
            raise if started || NOT_SUPPORTED.exclude?(e.class.name)

            yield
          end

        private

          # Mongoid 9, which runs after_commit callbacks only for its own API.
          def with_transaction(model, body)
            result = nil
            model.transaction do
              result = body.call
              raise ::Mongoid::Errors::Rollback unless result
            end
            result
          end

          # Mongoid 8 has sessions but no transaction API of its own.
          def with_session(model, body)
            model.with_session do |session|
              session.start_transaction
              begin
                result = body.call
              rescue StandardError
                session.abort_transaction
                raise
              end
              result ? session.commit_transaction : session.abort_transaction
              result
            end
          end
        end
      end
    end
  end
end
