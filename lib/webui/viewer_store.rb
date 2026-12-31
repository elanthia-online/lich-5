# frozen_string_literal: true

require 'securerandom'
require 'monitor'
require_relative 'component'
require_relative 'protocol'
require_relative 'value_helpers'

module Lich
  module WebUI
    # Per-page viewer attachments and viewer-local state.
    class ViewerStore
      RECONNECT_WINDOW = 60
      LIVE_ATTACHMENT_LIMIT = 1024
      # Reserve retention capacity at admission so every disconnect keeps its 60s window.
      # This bounds live plus resumable attachments, including reconnect churn.
      RETAINED_ATTACHMENT_LIMIT = 4096
      WIDGET_ADMISSION_WINDOW = 30
      RELEASE_ADMISSION_WINDOW = 30
      # Generations of tree shapes (ControlIdentities) kept per viewer for stale
      # replay. An event older than this is refused, and the browser's own
      # retry, which aligns the trees the same way, takes over.
      REPLAY_IDENTITY_GENERATIONS = 8
      # Viewer values of vanished controls kept per viewer, by the control's
      # place (ControlIdentities), until a control appears there. The oldest are
      # forgotten first.
      PARKED_VALUE_LIMIT = 256
      # +cid+ names the control a stale event was redirected to, when its ID moved.
      Admission = Data.define(:render, :widget_revision, :accepted_at, :cid)
      ReleaseAdmission = Data.define(:render, :epoch, :cid, :accepted_at)
      ReleaseEpoch = Struct.new(:signature, :generation, :started_at)
      Snapshot = Data.define(:page, :viewer_id, :render, :values, :input_requests)
      # Disconnected routing captured when a resume consumes it, so #resuspend can restore it.
      Suspension = Data.define(:connection_id, :expires_at, :resume_state)

      # One viewer capability and its retained delivery/admission bookkeeping.
      class Attachment
        attr_accessor :connection_id, :render, :delivered_generation, :expires_at, :resume_state
        attr_accessor :widget_signature, :widget_generation, :widget_started_at, :widget_revision, :widget_request
        attr_reader :viewer_id, :resume_token, :address, :page, :input_requests
        attr_reader :release_epochs
        # @return [Hash{Integer => ControlIdentities}] tree shapes by delivered generation
        attr_reader :control_identities
        # @return [Hash{Integer => Array(Hash{Symbol => Object}, Component)}] values of vanished
        #   controls by place, with the component each was
        attr_reader :parked_values
        # @return [Hash{Object => String}] the table each unacknowledged table
        #   change applies to, by hold, at the table's ID in the delivered render
        attr_reader :held_tables
        attr_accessor :release_request

        # Creates independent viewer identity, resume capability, and local state for a page.
        # The resume token is server-generated; no render is delivered yet.
        # @param connection_id [String] authenticated transport identity
        # @param address [String] opaque registered page address
        # @param page [Page] exact page receiving the viewer
        # @param mutex [Monitor] owning store monitor for coherent public state copies
        # @return [Attachment] independent viewer capability and state
        def initialize(connection_id:, address:, page:, mutex: Monitor.new)
          @mutex = mutex
          @connection_id = connection_id
          @viewer_id = "attachment-#{SecureRandom.hex(16)}".freeze
          @resume_token = "resume-#{SecureRandom.hex(16)}".freeze
          @address = address.freeze
          @page = page
          @values = {}
          @input_requests = {}
          @delivered_read_only = {}
          @render = nil
          @delivered_generation = nil
          @expires_at = nil
          @resume_state = :fresh
          @widget_signature = @widget_generation = @widget_started_at = @widget_request = nil
          @widget_revision = 0
          @release_epochs = {}
          @release_request = nil
          @control_identities = {}
          @parked_values = {}
          @held_tables = {}
          @suspension = nil
        end

        # @return [Hash] detached viewer values, including copied mutable keys and leaves
        def values = state_snapshot(@values)

        # @return [Hash] detached evidence of the read-only text delivered to this viewer
        def delivered_read_only = state_snapshot(@delivered_read_only)

        # Names this viewer by class, identity and resume state only. The default
        # inspect would print the resume token, values and page. Ruby's pp prints
        # through it too.
        # @return [String] bounded inspection text
        def inspect
          "#<#{self.class.name} viewer_id=#{viewer_id.inspect} resume_state=#{resume_state.inspect}>"
        end

        # Serializes as the same opaque summary as inspect, so YAML never prints
        # the resume token or walks the state behind it.
        # @param coder [Psych::Coder] coder receiving the scalar
        # @return [void]
        def encode_with(coder)
          coder.scalar = inspect
        end

        private

        # Store-only access; callers must hold the owning store monitor.
        # @return [Hash] live viewer overrides
        def mutable_values = @values

        # Store-only access; callers must hold the owning store monitor.
        # @return [Hash] live read-only delivery evidence
        def mutable_delivered_read_only = @delivered_read_only

        # Store-only access; callers must hold the owning store monitor.
        # @return [Suspension, nil] routing replaced by the latest resume, until it is re-suspended
        attr_accessor :suspension

        # Copies under the same monitor as store updates; callers own their returned copy.
        # @param state [Hash] live attachment state
        # @return [Hash] recursively detached keys, containers and strings
        def state_snapshot(state)
          @mutex.synchronize do
            state.to_h { |key, value| [ValueHelpers.deep_copy(key), ValueHelpers.deep_copy(value)] }
          end
        end
      end

      # Creates connection/resume indexes with an injectable monotonic expiry clock.
      # @param clock [#call] elapsed seconds used for reconnect deadlines
      # @return [ViewerStore]
      def initialize(clock: -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) })
        @clock = clock
        @by_connection = {}
        @by_resume = {}
        @mutex = Monitor.new
      end

      # Names this store by class and retained viewer count only. The default
      # inspect would print every resume token and attachment. The count is read
      # without the store monitor so inspection cannot block on it. Ruby's pp
      # prints through it too.
      # @return [String] bounded inspection text
      def inspect
        "#<#{self.class.name} attachments=#{@by_resume.size}>"
      end

      # Serializes as the same opaque summary as inspect, so YAML never prints
      # the resume index or walks the attachments behind it.
      # @param coder [Psych::Coder] coder receiving the scalar
      # @return [void]
      def encode_with(coder)
        coder.scalar = inspect
      end

      # Attaches one viewer per connection/page pair, or resumes a disconnected one.
      # A token that is no longer resumable (expired, closed or unknown) is not an error:
      # the viewer is attached fresh with no retained state, and its +resume_state+ is
      # +:expired+ so the caller can show the reset. Otherwise +resume_state+ is +:resumed+
      # for a matched token and +:fresh+ when no token was offered.
      # @param connection_id [String] authenticated connection identifier
      # @param address [String] registered page address
      # @param page [Page] page receiving the viewer
      # @param resume_token [String, nil] previous attachment's reconnect token
      # @return [Attachment] the new or resumed viewer, with its +resume_state+ set
      # @raise [Error] if this connection already views the page, the token belongs to
      #   another page, or the token's viewer is still attached
      # @raise [Protocol::Refusal] when live or retained attachment capacity is full
      def attach(connection_id:, address:, page:, resume_token: nil)
        @mutex.synchronize do
          expire_locked!
          raise Error, 'viewer is already attached' if @by_connection.key?([connection_id, address])

          if @by_connection.size >= LIVE_ATTACHMENT_LIMIT
            raise Protocol::Refusal.new(:attachment_limit, 'live viewer attachment limit reached; close an unused viewer')
          end
          attachment = resume_token && @by_resume[resume_token]
          if attachment
            raise Error, 'resume token belongs to another page' unless attachment.address == address
            raise Error, 'viewer is already attached' unless attachment.expires_at

            remove_connection_mapping!(attachment)
            attachment.__send__(
              :suspension=,
              Suspension.new(connection_id: attachment.connection_id, expires_at: attachment.expires_at,
                             resume_state: attachment.resume_state)
            )
            attachment.connection_id = connection_id
            attachment.expires_at = nil
            attachment.resume_state = :resumed
          else
            if @by_resume.size >= RETAINED_ATTACHMENT_LIMIT
              raise Protocol::Refusal.new(:attachment_limit, 'retained viewer attachment limit reached; close a viewer or wait for expiry')
            end
            attachment = Attachment.new(connection_id: connection_id, address: address, page: page, mutex: @mutex)
            attachment.resume_state = :expired if resume_token
            @by_resume[attachment.resume_token] = attachment
          end
          @by_connection[[connection_id, address]] = attachment
          attachment
        end
      end

      # Undoes a resume whose render could not be delivered, so the viewer keeps its resume.
      # The attachment leaves connection routing and gets back the connection identity,
      # resume state and original expiry it had before #attach resumed it; values and the
      # resume token are untouched. The original deadline is kept, not extended: a viewer
      # past it expires on the next store access, as if the resume had never happened.
      # Only the latest resume of a still-attached viewer can be undone, once; anything
      # else (a fresh or expired-token attachment, a closed or disconnected viewer, a
      # second call) is left as it is.
      # @param attachment [Attachment] viewer returned by #attach with +resume_state+ +:resumed+
      # @return [Boolean] true when re-suspended, false when there was no resume to undo
      def resuspend(attachment)
        @mutex.synchronize do
          suspension = attachment.__send__(:suspension)
          next false unless suspension && !attachment.expires_at && @by_resume[attachment.resume_token].equal?(attachment)

          remove_connection_mapping!(attachment)
          attachment.connection_id = suspension.connection_id
          attachment.expires_at = suspension.expires_at
          attachment.resume_state = suspension.resume_state
          attachment.__send__(:suspension=, nil)
          true
        end
      end

      # Finds a live connection/page attachment after expiring stale resume entries.
      # @param connection_id [String] authenticated transport identity
      # @param address [String] opaque registered page address
      # @return [Attachment]
      # @raise [Error] when the connection is not attached to that page
      def fetch(connection_id:, address:)
        @mutex.synchronize do
          expire_locked!
          @by_connection.fetch([connection_id, address])
        end
      rescue KeyError
        raise Error, 'viewer is not attached to page'
      end

      # Removes connection routing while retaining state for the bounded resume window.
      # @param connection_id [String] authenticated transport identity
      # @return [Array<Attachment>] disconnected attachments for lifecycle notifications
      def transient_disconnect(connection_id)
        @mutex.synchronize do
          attachments = @by_connection.each_value.select { |attachment| attachment.connection_id == connection_id }.uniq
          attachments.each do |attachment|
            attachment.expires_at = @clock.call + RECONNECT_WINDOW
            attachment.__send__(:suspension=, nil)
            retire_widget_admission!(attachment)
          end
          @by_connection.delete_if { |(candidate, _address), _attachment| candidate == connection_id }
          attachments
        end
      end

      # Destroys one attachment immediately, including its resume capability and values.
      # @param connection_id [String] authenticated transport identity
      # @param address [String] opaque registered page address
      # @return [Attachment, nil] removed attachment
      def close(connection_id:, address:)
        @mutex.synchronize do
          attachment = @by_connection.delete([connection_id, address])
          destroy_locked!(attachment) if attachment
          attachment
        end
      end

      # Destroys all live and resumable attachments for this exact page instance.
      # @param page [Page] exact page instance receiving or retiring viewers
      # @return [void]
      def destroy_page(page)
        @mutex.synchronize do
          @by_resume.values.select { |attachment| attachment.page.equal?(page) }.uniq.each do |attachment|
            destroy_locked!(attachment)
          end
        end
      end

      # Snapshots active page attachments; disconnected resume entries do not count.
      # @param page [Page] exact page instance receiving or retiring viewers
      # @return [Array<Attachment>]
      def attachments_for(page)
        @mutex.synchronize do
          expire_locked!
          @by_resume.values.select { |attachment| attachment.page.equal?(page) && !attachment.expires_at }.uniq
        end
      end

      # Resolves an active viewer within an exact page instance.
      # @param page [Page] exact page instance receiving or retiring viewers
      # @param viewer_id [String] server-generated page viewer identity
      # @return [Attachment]
      # @raise [Error] for absent, expired, or disconnected viewers
      def attachment_for_viewer(page, viewer_id)
        @mutex.synchronize do
          expire_locked!
          @by_resume.values.find do |attachment|
            attachment.page.equal?(page) && attachment.viewer_id == viewer_id && !attachment.expires_at
          end
        end || raise(Error.new('viewer is not attached to page', page_id: page.id))
      end

      private

      # Resolves store-owned state without exposing it through public attachment readers.
      # Must be called under the store monitor; detached snapshots keep their local map.
      # @param attachment [Attachment, Snapshot] live viewer or captured state
      # @return [Hash] writable viewer values
      def attachment_values(attachment)
        attachment.is_a?(Attachment) ? attachment.__send__(:mutable_values) : attachment.values
      end

      # @param attachment [Attachment] live viewer, accessed under the store monitor
      # @return [Hash] writable delivery evidence
      def attachment_read_only(attachment)
        attachment.__send__(:mutable_delivered_read_only)
      end

      # Destroys expired disconnected attachments while the store mutex is held.
      # @return [void]
      # @api private
      def expire_locked!
        now = @clock.call
        @by_resume.values.select { |attachment| attachment.expires_at && attachment.expires_at <= now }.uniq.each do |attachment|
          destroy_locked!(attachment)
        end
      end

      # Clears connection/resume indexes, values, and render references under the store mutex.
      # @param attachment [Attachment, nil] attachment to retire, or nil for an already-missing target
      # @return [void]
      # @api private
      def destroy_locked!(attachment)
        return unless attachment

        remove_connection_mapping!(attachment)
        @by_resume.delete(attachment.resume_token)
        attachment_values(attachment).clear
        attachment.input_requests.clear
        attachment.control_identities.clear
        attachment.parked_values.clear
        attachment.held_tables.clear
        attachment_read_only(attachment).clear
        attachment.render = nil
        attachment.delivered_generation = nil
        attachment.__send__(:suspension=, nil)
        retire_widget_admission!(attachment)
      end

      # Deletes only mappings to this exact attachment object, including superseded aliases.
      # @param attachment [Attachment] exact viewer/page association
      # @return [void]
      # @api private
      def remove_connection_mapping!(attachment)
        @by_connection.delete_if { |_key, candidate| candidate.equal?(attachment) }
      end
    end
  end
end

require_relative 'viewer_store/identities'
require_relative 'viewer_store/admission'
require_relative 'viewer_store/signatures'
require_relative 'viewer_store/values'
require_relative 'viewer_store/reconciliation'
require_relative 'viewer_store/snapshots'
