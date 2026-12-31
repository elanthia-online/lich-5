# frozen_string_literal: true

module Lich
  module WebUI
    class ViewerStore
      # Serializes event validation and queue admission with delivery/detachment.
      # The yielded runtime work may enqueue callbacks, but never runs script code.
      # Only unchanged transfer/release authority can outlive a paint generation;
      # compressed epochs and the last few generations' control identities are
      # retained per viewer, never a render history.
      # @param attachment [Attachment] exact viewer/page association
      # @param message [Hash] validated event envelope with generation and optional request
      # @return [Object] runtime admission result, or :queued for a duplicate request
      # @yieldparam admission [Admission, ReleaseAdmission] captured gesture authority
      # @raise [Protocol::Refusal] for obsolete generations or a departed viewer
      def admit_event(attachment, message)
        @mutex.synchronize do
          unless live_attachment?(attachment)
            raise Protocol::Refusal.new(:attachment, 'viewer is no longer attached')
          end
          widget_drop = message[:event].to_s == 'widget_drop'
          return admit_release(attachment, message) { |admission| yield admission } if %w[pointer_release pointer_motion].include?(message[:event].to_s)

          generation = message[:generation]
          current = attachment.delivered_generation
          compatible = widget_drop && attachment.widget_generation && generation.is_a?(Integer) &&
                       generation.between?(attachment.widget_generation, current) &&
                       @clock.call - attachment.widget_started_at < WIDGET_ADMISSION_WINDOW &&
                       attachment.render.submissions.fetch(message[:cid], []).empty?
          target = stale_target(attachment, message, current) unless generation == current || compatible
          unless generation == current || compatible || target
            raise Protocol::Refusal.new(:stale_generation, 'stale generation', generation: current)
          end
          request = message[:request] if widget_drop && message[:request].is_a?(Integer)
          return :queued if request && attachment.widget_request && request <= attachment.widget_request

          admission = Admission.new(widget_drop ? attachment.render : nil, attachment.widget_revision, @clock.call, target)
          result = yield admission
          attachment.widget_request = request if request && result == :queued
          result
        end
      end

      # Checks queued transfers without holding the store lock during script code.
      # The captured callback/render retain admission-time identity; later state
      # changes retire queued work instead of selecting a replacement source.
      # @param attachment [Attachment] exact viewer/page association
      # @param admission [Admission] captured widget revision and admission time
      # @return [Boolean]
      def widget_admission_current?(attachment, admission)
        @mutex.synchronize do
          live_attachment?(attachment) && attachment.widget_revision == admission.widget_revision &&
            @clock.call - admission.accepted_at < WIDGET_ADMISSION_WINDOW
        end
      end

      # Rechecks the exact release surface epoch before queued user code runs.
      # @param attachment [Attachment] original admitting viewer
      # @param admission [ReleaseAdmission] captured surface epoch and queue time
      # @return [Boolean] whether the queued callback still has live authority
      def release_admission_current?(attachment, admission)
        @mutex.synchronize do
          live_attachment?(attachment) && attachment.release_epochs[admission.cid].equal?(admission.epoch) &&
            @clock.call - admission.accepted_at < RELEASE_ADMISSION_WINDOW
        end
      end

      private

      # A browser retries a stale toggle, plain button press or wheel movement
      # against the newer tree, on the control the user acted on wherever it now is (app.js
      # replayRenderIntents, locateControl). Doing that here instead keeps the user's order: a
      # retry sent after the refusal could land behind the user's next action,
      # so a checkbox change followed by Close ran the Close first and lost the
      # change. The event then goes through the same validation against the
      # current tree as the retry would. The same holds for a choice (an
      # editable one sends its text on every keystroke, in order) and for a
      # table event that names its rows by key: the contract asks for stable
      # row IDs (Contract::TABLE_PROPERTIES; ListSettingsForm derives them from
      # the row's content), and the browser retries such an event unchanged too.
      # A table that keys rows by position instead gets the row now at that
      # position, as the browser's retry would. The launcher's Manual Entry
      # list does (character-<index>); it changes only at sign-in and Disconnect,
      # and must switch to content keys if it is ever refreshed in place.
      # Without this admission, a cell edit or selection sent against the old
      # tree ran after a plain button pressed once the new one arrived, so a
      # Save or Read callback saw the table without the user's change. A table
      # event whose rows the current tree no longer has keeps the strict check.
      # Text inputs, drops and submissions keep it as well.
      # Caller holds the store monitor.
      # @param attachment [Attachment] live viewer
      # @param message [Hash] validated event envelope
      # @param current [Integer] the viewer's delivered generation
      # @return [String, nil] ID of the control to apply the event to, or nil to refuse it
      # @api private
      def stale_target(attachment, message, current)
        generation = message[:generation]
        return unless generation.is_a?(Integer) && generation.positive? && current && generation < current
        return if message.key?(:submission)

        # Follow the control the user acted on by aligning the trees, never by
        # ID alone: an unkeyed sibling inserted or removed before it moves
        # positional IDs, so a stale press of Save could otherwise run the Delete
        # that took its ID. Strict: a vanished neighbour refuses it, since a
        # per-row action could now be another row's.
        sent = attachment.control_identities[generation]
        shown = attachment.control_identities[current]
        cid = sent && shown&.locate(sent, message[:cid], strict: true)
        component = cid && attachment.render&.tree&.find(cid)
        return unless component
        # A control relabelled since (a keyed Start that became Stop) is not the
        # button the user pressed.
        return unless shown.sign_by_cid[cid] == sent.sign_by_cid[message[:cid]]

        # Wheel movement is relative, so over the same part it is the same
        # intent in the newer tree. Refused, a fast wheel over a page that
        # redraws several times a second lost the notches sent while a render
        # was on its way.
        return cid if message[:event].to_s == 'scroll'

        case [component.type, message[:event].to_s]
        when [:checkbox, 'change'], [:toggle, 'change'], [:select, 'change'] then cid
        when [:button, 'activate'] then cid if attachment.render.submissions.fetch(cid, []).empty?
        when *STALE_TABLE_EVENTS then cid if table_rows_present?(component, message[:payload])
        end
      end

      # Table events that name rows by key, which a stale event may apply to the
      # current tree while every row it names is still there.
      STALE_TABLE_EVENTS = %w[selection_change cursor_change cell_edit row_activate row_toggle].map { |name| [:table, name] }.freeze
      private_constant :STALE_TABLE_EVENTS

      # Whether every row a table event names is in the current tree.
      # @param component [Component] current table
      # @param payload [Hash, nil] event fields, not yet validated
      # @return [Boolean]
      # @api private
      def table_rows_present?(component, payload)
        return false unless payload.is_a?(Hash)

        named = payload.key?(:rows) ? payload[:rows] : [payload[:row]]
        return false unless named.is_a?(Array)

        keys = component.props[:rows].to_h { |row| [(row[:key] || row['key']).to_s, true] }
        named.all? { |key| key.is_a?(String) && keys.key?(key) }
      end

      # Checks connection identity as well as transient-disconnect state.
      # Caller holds the store monitor; no resume token alone authorizes events.
      # @param attachment [Attachment] candidate live viewer
      # @return [Boolean] whether this exact attachment remains routed
      # @api private
      def live_attachment?(attachment)
        @by_connection[[attachment.connection_id, attachment.address]].equal?(attachment) && !attachment.expires_at
      end

      # Clears transfer/release epochs on disconnect or permanent destruction.
      # @param attachment [Attachment] viewer whose queued authority is retired
      # @return [Integer] advanced transfer revision
      # @api private
      def retire_widget_admission!(attachment)
        attachment.release_epochs.clear
        attachment.release_request = nil
        attachment.widget_signature = attachment.widget_generation = attachment.widget_started_at = attachment.widget_request = nil
        attachment.widget_revision += 1
      end

      # Admits only unchanged release surfaces, never submitted forms or arbitrary
      # stale event families. Request high-water marks prevent duplicate callbacks
      # across surface replacement and time-window renewal.
      # @param attachment [Attachment] live viewer protected by the store monitor
      # @param message [Hash] correlated release envelope, still subject to validation
      # @return [Object] validation/enqueue result, or :queued for a duplicate
      # @yieldparam admission [ReleaseAdmission] coherent callback render and epoch
      # @raise [Protocol::Refusal] for a generation outside the surface epoch
      # @api private
      def admit_release(attachment, message)
        epoch = attachment.release_epochs[message[:cid]]
        generation = message[:generation]
        current = attachment.delivered_generation
        compatible = epoch && generation.is_a?(Integer) && generation.between?(epoch.generation, current) &&
                     @clock.call - epoch.started_at < RELEASE_ADMISSION_WINDOW &&
                     attachment.render.submissions.fetch(message[:cid], []).empty?
        unless generation == current || compatible
          raise Protocol::Refusal.new(:stale_generation, 'stale generation', generation: current)
        end
        request = message[:request] if message[:request].is_a?(Integer)
        return :queued if request && attachment.release_request && request <= attachment.release_request

        admission = ReleaseAdmission.new(attachment.render, epoch, message[:cid], @clock.call)
        result = yield admission
        attachment.release_request = request if request && result == :queued
        result
      end
    end
  end
end
