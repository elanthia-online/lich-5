# frozen_string_literal: true

module Lich
  module WebUI
    class Runtime
      private

      # Validates and transfers a submission to the dispatcher with explicit disposal.
      # @param connection [Object] authenticated viewer connection
      # @param message [Hash] decoded event and submission values
      # @return [Symbol] :queued after dispatch accepts ownership
      # @raise [Protocol::Refusal] for invalid events or queue overflow
      # @api private
      def event(connection, message)
        attachment = fetch_attachment(connection, message[:page])
        @viewers.admit_event(attachment, message) do |admission|
          dispatch_event(connection, attachment, message, admission)
        rescue Protocol::Refusal => error
          # A wheel notch that crossed the render which disabled, hid or unbound
          # its part is only late. The browser drops a late event quietly and
          # reports any other refusal as an error, one per notch in flight.
          raise unless message[:event].to_s == 'scroll' && message[:generation] != attachment.delivered_generation &&
                       %i[payload unbound].include?(error.reason)

          raise Protocol::Refusal.new(:stale_generation, error.message, generation: attachment.delivered_generation)
        end
      end

      # Validates and enqueues against the render protected by ViewerStore admission.
      # Script callbacks run only on the dispatcher, outside the store monitor.
      # @param connection [Object] authenticated transport receiving any refusal
      # @param attachment [ViewerStore::Attachment] coherently admitted viewer
      # @param message [Hash] event envelope with validated protocol fields
      # @param admission [Object] captured render and bounded gesture authority
      # @return [Symbol] :queued after validation and dispatcher submission
      # @api private
      def dispatch_event(connection, attachment, message, admission)
        # A stale event admitted against the current tree (ViewerStore#stale_target)
        # goes to the control the user acted on, which may have moved to another
        # ID; refusals still name the sent ID.
        component = find_component!(attachment, admission.cid || message[:cid])
        payload = @validator.validate_event!(
          component.type, message[:event], message[:payload] || {}, props: component.props,
          owner: owner_label(attachment.page.owner), page_id: attachment.page.id, cid: component.cid
        )
        callback = attachment.render.bindings[[component.cid, message[:event].to_sym]]
        raise Protocol::Refusal.new(:unbound, 'component event has no server binding') unless callback

        if message[:event].to_sym == :pointer_motion && !component.props[:pointer_tracking]
          raise Protocol::Refusal.new(:payload, 'pointer measurement requires tracking opt-in')
        end

        if component.type == :table && message[:event].to_sym == :row_drop
          source = find_component!(attachment, payload[:source])
          unless source.type == :table && component.props[:transfer_group] &&
                 source.props[:transfer_group] == component.props[:transfer_group] &&
                 source.props[:rows].any? { |row| row[:key] == payload[:row] }
            raise Protocol::Refusal.new(:payload, 'row transfer is outside its declared table group')
          end
        end

        if message[:event].to_sym == :widget_drop
          source = find_component!(attachment, payload[:source])
          valid = component.props[:drag_destination] && source.props[:drag_source] &&
                  widget_transfer_available?(attachment.render.tree, component.cid) &&
                  widget_transfer_available?(attachment.render.tree, source.cid) &&
                  payload[:allocations].map { |item| item[:cid] } == component.children.map(&:cid)
          raise Protocol::Refusal.new(:payload, 'widget transfer requires live enabled peers and matching children') unless valid
        end

        if message[:event].to_sym == :pointer_release && !widget_transfer_available?(attachment.render.tree, component.cid)
          raise Protocol::Refusal.new(:payload, 'pointer release target is hidden or disabled')
        end

        event_schema = Contract.schema(component.type)[:events].fetch(message[:event].to_sym)
        unavailable = interaction_disabled?(attachment.render.tree, component.cid)
        unless event_schema[:lifecycle]
          presentation = (attachment.render.tree.props[:presentation] || {}).merge(attachment.render.facilities[:presentation] || {})
          geometry_report = geometry_report?(attachment.render.tree, component, message[:event].to_sym)
          if presentation[:hidden] || (unavailable && !geometry_report)
            raise Protocol::Refusal.new(:payload, 'component interaction is disabled or its window is hidden')
          end
        end
        # Lifecycle cleanup (for example blur) from a disabled or hidden control
        # still runs, but carries the server-held value and changes no viewer state.
        retain_change = !(unavailable && event_schema[:lifecycle] && payload.key?(:value))
        payload = payload.merge(value: @viewers.input_value(attachment, component)).freeze unless retain_change
        # A select notification represents a transition, including when a client
        # resubmits its already selected tab before the next render arrives.
        if component.type == :tabs && message[:event].to_sym == :select &&
           @viewers.property(attachment, component, :selected) == payload[:index]
          return :queued
        end
        snapshot = build_submission(attachment, component, message)
        return dispatch_radio_change(attachment, component) if component.type == :radio_option && message[:event].to_sym == :change
        if component.type == :table && message[:event].to_sym == :selection_change && callback.respond_to?(:prepare_selection)
          return dispatch_guarded_selection(attachment, component, payload, message[:request])
        end

        attachment.page.observe_window_geometry(payload) if component.type == :page && message[:event].to_sym == :configure
        if component.type == :page && message[:event].to_sym == :configure && payload[:monitors]
          attachment.page.observe_monitors(attachment.viewer_id, payload[:monitors])
        end
        @viewers.update(attachment, component, message[:event].to_sym, payload, message[:request]) if retain_change
        context = EventContext.new(
          attachment.viewer_id, attachment.page, component, message[:event].to_sym, payload, snapshot, admission.render
        )
        hold = @viewers.hold_table_change(attachment, component) if held_table_change?(component, context.event)
        @dispatcher.enqueue(
          owner: attachment.page.owner, page_id: attachment.page.id,
          viewer_id: attachment.viewer_id, cid: component.cid, event: context.event,
          coalescable: !event_schema[:terminal] && !event_schema[:lifecycle] && !event_schema[:ordered],
          cleanup: lambda {
            snapshot&.discard_sensitive!
            @viewers.release_table_change(attachment, hold) if hold
          }
        ) do
          if %i[widget_drop pointer_release].include?(context.event)
            run_bounded_gesture(attachment, admission, message, callback, context)
          elsif hold
            run_held_table_change(attachment, hold, message[:request], callback, context)
          else
            callback.call(context)
          end
        end
        dispatched = true
        if %i[widget_drop pointer_release].include?(context.event)
          log(:debug, "WebUI #{context.event} phase=queued request=#{message[:request]} generation=#{message[:generation]} admitted_generation=#{admission.render.generation}")
        end
        # A control already displays its own draft. Redrawing on blur needlessly
        # changes generation before the following Save arrives. Structural
        # choices still need a render; callbacks schedule their own other edits.
        schedule_refresh(attachment.page) if event_schema[:structural]
        clear_sensitive_client(connection, snapshot)
        :queued
      rescue Dispatcher::OverflowError
        @viewers.close(connection_id: connection.viewer_id, address: message[:page])
        connection.close
        raise Protocol::Refusal.new(:overflow, 'viewer event queue overflow')
      ensure
        snapshot&.discard_sensitive! unless dispatched
      end

      # Retires obsolete queued gestures and records callback completion separately
      # from native browser delivery. No store monitor is held while user code runs.
      # @param attachment [ViewerStore::Attachment] viewer that admitted the gesture
      # @param admission [Object] captured render and bounded epoch identity
      # @param message [Hash] request metadata used for phase diagnostics
      # @param callback [#call] captured server binding, never a replacement binding
      # @param context [EventContext] validated component, payload and render
      # @return [void]
      # @raise [StandardError] callback failure, logged and propagated to dispatcher
      # @api private
      def run_bounded_gesture(attachment, admission, message, callback, context)
        current = if context.event == :pointer_release
                    @viewers.release_admission_current?(attachment, admission)
                  else
                    @viewers.widget_admission_current?(attachment, admission)
                  end
        unless current
          log(:debug, "WebUI #{context.event} phase=retired request=#{message[:request]}")
          return
        end
        callback.call(context)
        log(:debug, "WebUI #{context.event} phase=completed request=#{message[:request]}")
      rescue StandardError => error
        log(:error, "WebUI #{context.event} phase=failed request=#{message[:request]} error=#{error.class}")
        raise
      end

      # Table changes the browser shows before the server has them and holds
      # until a render acknowledges them (app.js captureRenderState).
      # @param component [Component] validated target component
      # @param event [Symbol] event name
      # @return [Boolean]
      # @api private
      def held_table_change?(component, event)
        component.type == :table && %i[selection_change cursor_change cell_edit].include?(event)
      end

      # Runs a held table change's callback and acknowledges the change once the
      # server holds its value, in owner order, at the ID the table has then
      # (ViewerStore#hold_table_change). A selection or cursor is held since
      # admission (ViewerStore#update), so it is acknowledged before the
      # callback and any render the callback sends names it. A cell edit's value
      # exists only once the callback has applied it, so it is acknowledged
      # after; a render that went out while the callback ran (the callback's own
      # Lich::WebUI.refresh, or another thread's) did not name it, so one more
      # render follows the acknowledgement.
      # @param attachment [ViewerStore::Attachment] viewer that sent the change
      # @param hold [Object] the change's ViewerStore#hold_table_change
      # @param request [Integer, nil] the change's request ID
      # @param callback [#call] captured server binding
      # @param context [EventContext] validated change
      # @return [void]
      # @api private
      def run_held_table_change(attachment, hold, request, callback, context)
        unless context.event == :cell_edit
          @viewers.acknowledge(attachment, hold, request)
          return callback.call(context)
        end

        before = @viewers.delivered_generation(attachment)
        begin
          callback.call(context)
        ensure
          @viewers.acknowledge(attachment, hold, request)
          schedule_follow_up(attachment.page) if request.is_a?(Integer) && @viewers.delivered_generation(attachment) != before
        end
      end

      # Schedules a render that follows a callback, unless the callback closed
      # its page or terminated its owner, which leaves nothing to render.
      # @param page [Page] page the callback belongs to
      # @return [void]
      # @raise [Error] when scheduling fails for a page that is still registered
      # @api private
      def schedule_follow_up(page)
        schedule_refresh(page)
      rescue Error
        raise if @registry.pages_for(page.owner).any? { |registered| registered.equal?(page) }
      end

      # Evaluate guarded proposals in owner order against current live selection.
      # Rejection/failure never commits a proposed value. Refresh also restores
      # optimistic browser selection after a veto; no second draft store exists.
      # The job finds the table where it is when the job runs, and the request
      # is acknowledged there however the proposal ends, so a veto's restoring
      # render replaces the browser's held selection.
      # @param attachment [ViewerStore::Attachment] exact admitted viewer/page association
      # @param admitted [Component] table the selection was admitted against
      # @param payload [Hash] validated event fields
      # @param request [Integer, nil] the event's request ID
      # @return [Symbol]
      # @api private
      def dispatch_guarded_selection(attachment, admitted, payload, request)
        hold = @viewers.hold_table_change(attachment, admitted)
        @dispatcher.enqueue(owner: attachment.page.owner, page_id: attachment.page.id,
                            viewer_id: attachment.viewer_id, cid: admitted.cid, event: :selection_change, coalescable: true,
                            cleanup: -> { @viewers.release_table_change(attachment, hold) }) do
          live = begin
            @viewers.attachment_for_viewer(attachment.page, attachment.viewer_id)
          rescue Error
            nil
          end
          next unless live.equal?(attachment)
          cid = @viewers.held_table(attachment, hold)
          component = cid && attachment.render.tree.find(cid)
          callback = attachment.render.bindings[[cid, :selection_change]]
          next unless component && callback.respond_to?(:prepare_selection)

          context = EventContext.new(attachment.viewer_id, attachment.page, component, :selection_change, payload, nil)
          previous = @viewers.property(attachment, component, :selected) || []
          restore = true
          begin
            proposed = callback.prepare_selection(context)
            accepted = @validator.validate_event!(:table, :selection_change, proposed, props: component.props,
                                                  owner: owner_label(attachment.page.owner), page_id: attachment.page.id, cid: cid)
            @viewers.update(attachment, component, :selection_change, accepted)
            callback.call(context.with(payload: accepted)) unless accepted[:rows] == previous
            # Keep the failure default until the changed callback also succeeds.
            # Accepted browser state needs no restoration paint when it matches.
            restore = accepted[:rows] != payload[:rows]
          ensure
            @viewers.acknowledge(attachment, hold, request)
            schedule_follow_up(attachment.page) if restore
          end
        end
        :queued
      end

      # Selects a radio member atomically and dispatches deselection before selection.
      # The viewer store owns all group state; no adapter keeps a parallel draft map.
      # @param attachment [ViewerStore::Attachment] exact admitted viewer/page association
      # @param component [Component] current tree component
      # @return [Symbol] :queued, including an unchanged selection with no callbacks
      # @api private
      def dispatch_radio_change(attachment, component)
        changed = @viewers.select_radio_option(attachment, component)
        callbacks = changed.filter_map do |member, checked|
          callback = attachment.render.bindings[[member.cid, :change]]
          [callback, EventContext.new(attachment.viewer_id, attachment.page, member, :change, { value: checked }.freeze, nil)] if callback
        end
        return :queued if callbacks.empty?

        @dispatcher.enqueue(owner: attachment.page.owner, page_id: attachment.page.id,
                            viewer_id: attachment.viewer_id, cid: component.cid, event: :change, coalescable: false) do
          callbacks.each { |callback, context| callback.call(context) }
        end
        :queued
      end

      # Resolves disabled or hidden state, including any disabled or hidden ancestor,
      # in the delivered tree without changing local properties. Hidden controls are
      # not displayed, so they admit no interaction (the same visibility policy as
      # widget transfers).
      # @param component [Component] current subtree
      # @param cid [String] target identity
      # @param inherited [Boolean] disabled or hidden state of ancestors
      # @return [Boolean, nil] effective state, or nil when absent from this subtree
      # @api private
      def interaction_disabled?(component, cid, inherited = false)
        disabled = inherited || component.props[:disabled] == true || component.props[:hidden] == true
        return disabled if component.cid == cid

        component.children.each do |child|
          result = interaction_disabled?(child, cid, disabled)
          return result unless result.nil?
        end
        nil
      end

      # Hidden text inputs with these keys are how the browser reports a window's
      # geometry. Nobody can type in them, so their change is an observation, not
      # an interaction with a hidden control. The browser matches the same two
      # names where it starts trackWindowGeometry (assets/renderers_inputs.js);
      # rename or retire them there and here together. This exception is
      # temporary: remove it once the launcher reports through the page's typed
      # configure event and no page declares either key.
      GEOMETRY_REPORT_SUFFIXES = %w[/text_input:window-geometry /text_input:window-content-geometry].freeze
      private_constant :GEOMETRY_REPORT_SUFFIXES

      # Reports whether an event is a window-geometry report. It is one only when
      # the field's own hidden flag is the sole reason it is unavailable: a
      # disabled field, or one under a hidden or disabled ancestor, is not.
      # @param tree [Component] root of the rendered tree
      # @param component [Component] event target
      # @param event [Symbol] event name
      # @return [Boolean] true for a geometry report that may be delivered
      # @api private
      def geometry_report?(tree, component, event)
        return false unless event == :change && component.type == :text_input
        return false unless GEOMETRY_REPORT_SUFFIXES.any? { |suffix| component.cid.end_with?(suffix) }
        return false unless component.props[:hidden] == true && component.props[:disabled] != true

        ancestor_interaction_disabled?(tree, component.cid) == false
      end

      # Reports whether any ancestor of a component is hidden or disabled,
      # leaving the component's own flags out.
      # @param component [Component] current tree component
      # @param cid [String] page-local component identity
      # @param inherited [Boolean] hidden or disabled ancestor state
      # @return [Boolean, nil] ancestor state, or nil when absent from this subtree
      # @api private
      def ancestor_interaction_disabled?(component, cid, inherited = false)
        return inherited if component.cid == cid

        disabled = inherited || component.props[:disabled] == true || component.props[:hidden] == true
        component.children.each do |child|
          result = ancestor_interaction_disabled?(child, cid, disabled)
          return result unless result.nil?
        end
        nil
      end

      # Widget transfers cannot originate in a hidden or disabled ancestor.
      # @param component [Component] current tree component
      # @param cid [String] page-local component identity
      # @param unavailable [Boolean] hidden or disabled ancestor state
      # @return [Boolean, nil] availability, or nil when absent from this subtree
      # @api private
      def widget_transfer_available?(component, cid, unavailable = false)
        unavailable ||= component.props[:disabled] == true || component.props[:hidden] == true
        return !unavailable if component.cid == cid

        component.children.each do |child|
          result = widget_transfer_available?(child, cid, unavailable)
          return result unless result.nil?
        end
        nil
      end

      # Resolves a component within the viewer's delivered tree, not an arbitrary newer render.
      # @param attachment [ViewerStore::Attachment] exact admitted viewer/page association
      # @param cid [String] page-local component identity
      # @return [Component]
      # @raise [Protocol::Refusal] for an unknown delivered identity
      # @api private
      def find_component!(attachment, cid)
        component = attachment.render.tree.find(cid)
        return component if component

        raise Protocol::Refusal.new(:component_id, 'component is not registered for delivered page')
      end
    end
  end
end
