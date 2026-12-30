# frozen_string_literal: true

module Lich
  module WebUI
    class ViewerStore
      # Records the newest render accepted for one viewer and seeds its values.
      # Refresh and attach can finish out of order. An older render must not
      # replace the tree, lower the event generation, or invalidate selections.
      # Equal generations may be redelivered; existing viewer values survive.
      #
      # @param attachment [Attachment] viewer receiving the page render
      # @param render [Page::Render] validated render for the attachment's page
      # @return [void]
      def deliver(attachment, render)
        @mutex.synchronize do
          current = attachment.delivered_generation
          next if current && render.generation < current

          signature = widget_signature(render)
          now = @clock.call
          update_release_epochs(attachment, render, now)
          changed = signature != attachment.widget_signature
          if changed || !attachment.widget_started_at || now - attachment.widget_started_at >= WIDGET_ADMISSION_WINDOW
            attachment.widget_revision += 1 if changed
            attachment.widget_signature = signature
            attachment.widget_generation = signature && render.generation
            attachment.widget_started_at = now
          end
          previous_components = attachment.render ? attachment.render.tree.each.to_h { |node| [node.cid, node] } : {}
          before = current && attachment.control_identities[current]
          attachment.render = render
          attachment.delivered_generation = render.generation
          record_control_identities!(attachment, render)
          if before
            after = attachment.control_identities[render.generation]
            locate = after.locator(before)
            restored = follow_values!(attachment, before, after, locate, previous_components)
            # Seeding compares a table, tabs or select with its own previous state,
            # wherever it was, not with whatever held its ID before.
            previous_components = previous_components.each_with_object({}) do |(cid, node), moved|
              target = locate.call(cid)
              moved[target] = node if target
            end
            # A control given back its parked values is seeded against the
            # component it was when it vanished, so a table keeps the rows the
            # viewer collapsed rather than taking every row as new.
            previous_components.merge!(restored)
          end
          previous = attachment_values(attachment).select { |(_cid, property), value| property == :checked && value }.keys
          seed_values!(attachment, render.tree, previous_components)
          live_inputs = render.tree.each.select { |node| acknowledged_input?(node) }.to_h { |node| [node.cid, true] }
          attachment.input_requests.keep_if { |cid, _request| live_inputs.key?(cid) }
          render.tree.each.select { |node| node.type == :radio_option }.group_by { |node| node.props[:group] }.each_value do |members|
            selected = members.select { |node| attachment_values(attachment)[[node.cid, :checked]] }
            next if selected.length < 2

            retained = selected.find { |node| previous.include?([node.cid, :checked]) } || selected.first
            select_radio_option!(attachment, retained)
          end
        end
      end

      private

      # Keeps the identity of every control in this render for the last few
      # generations, so a stale event can follow the control the user acted on.
      # Requires the store mutex.
      # @param attachment [Attachment] viewer receiving the render
      # @param render [Page::Render] render just recorded for the viewer
      # @return [void]
      # @api private
      def record_control_identities!(attachment, render)
        identities = attachment.control_identities
        identities[render.generation] = control_identities(render.tree)
        identities.delete(identities.keys.min) while identities.size > REPLAY_IDENTITY_GENERATIONS
      end

      # Moves this viewer's values, input acknowledgements and held table changes to the ID their
      # control has in the new render. Values are keyed by component ID, and an
      # unkeyed sibling inserted or removed before a control moves its ID, so
      # left in place they would show on, and submit as, the control that took
      # it. Each control's values follow it as ControlIdentities#locate aligns
      # the trees; an acknowledgement belongs to a live edit and goes with it.
      # A control that cannot be followed (gone, or not distinguishable) sets
      # its values aside under its place (the content before it at every level,
      # in containers of the same type and label, and its own), with the values
      # it declared. They return, in a later render, only to a control at that
      # same place that declares the same values again and that no value
      # followed onto: an editor opened for another item, which declares that
      # item's text, starts from it. The new render seeds the declared values of
      # every other control.
      # Requires the store mutex.
      # @param attachment [Attachment] viewer receiving the render
      # @param before [ControlIdentities] shape of the previous render
      # @param after [ControlIdentities] shape of the new render
      # @param locate [Proc] after.locator(before)
      # @param previous [Hash{String => Component}] the previous render's components by ID
      # @return [Hash{String => Component}] the component each control given back its parked values was
      # @api private
      def follow_values!(attachment, before, after, locate, previous)
        values = attachment_values(attachment)
        parked = attachment.parked_values
        moved = {}
        fresh = {}
        restored = {}
        values.group_by { |(cid, _name), _value| cid }.each do |cid, entries|
          place = before.place_by_cid[cid]
          # The control's current values supersede any set aside at its place,
          # once for all of its properties.
          parked.delete(place)
          target = locate.call(cid)
          if target
            entries.each { |(_cid, name), value| moved[[target, name]] = value }
          elsif place
            parked[place] = [entries.to_h { |(_cid, name), value| [name, value] }, previous[cid]]
            fresh[place] = true
          end
        end
        occupied = moved.each_key.to_h { |target, _name| [target, true] }
        parked.keys.each do |place|
          # A control set aside in this very render did not vanish and come
          # back: it could not be told apart (a removed look-alike row whose
          # neighbour slid into its place), so its values do not return yet.
          next if fresh.key?(place)

          target = after.cid_by_place[place]
          next unless target && !occupied.key?(target)

          kept, component = parked[place]
          next unless attachment.render.tree.find(target)&.props&.slice(*kept.keys) == component&.props&.slice(*kept.keys)

          parked.delete(place)
          kept.each { |name, value| moved[[target, name]] = value }
          restored[target] = component
        end
        parked.shift while parked.size > PARKED_VALUE_LIMIT
        values.replace(moved)
        attachment.input_requests.replace(attachment.input_requests.filter_map do |cid, request|
          target = locate.call(cid)
          [target, request] if target
        end.to_h)
        # A held table change follows its table too, so its acknowledgement
        # names the table where it is when the change's job runs.
        attachment.held_tables.transform_values! { |cid| locate.call(cid) }
        attachment.held_tables.compact!
        restored
      end

      # Seeds only absent viewer fields and repairs removed select choices without fabricating events.
      # Requires the store mutex; existing unrelated viewer edits remain intact.
      # @param attachment [Attachment] exact viewer/page association
      # @param component [Component] validated delivered component
      # @param previous_components [Hash{String => Component}] previously delivered components keyed by identity
      # @return [void]
      # @api private
      def seed_values!(attachment, component, previous_components = {})
        schema = Contract.schema(component.type)
        schema[:properties].each do |name, definition|
          next unless definition[:scope] == :viewer && component.props.key?(name)
          next unless retain_value?(component, name)

          key = [component.cid, name]
          attachment_values(attachment)[key] = component.props[name] unless attachment_values(attachment).key?(key)
          # Option removal invalidates only viewers selecting the removed item.
          # Other viewers retain their own choice; no callback is fabricated.
          if component.type == :select && name == :value
            old_options = previous_components[component.cid]&.props&.fetch(:options, []) || []
            was_option = old_options.any? { |option| option[:value] == attachment_values(attachment)[key] }
            if (!component.props[:editable] || was_option) && component.props[:options].none? { |option| option[:value] == attachment_values(attachment)[key] }
              attachment_values(attachment)[key] = component.props[:empty_value] || component.props[name]
            end
          end
        end
        reconcile_table!(attachment_values(attachment), component, previous_components[component.cid]) if component.type == :table
        reconcile_tabs!(attachment_values(attachment), component, previous_components[component.cid]) if component.type == :tabs
        component.children.each { |child| seed_values!(attachment, child, previous_components) }
      end

      # Preserve each viewer's selected tab identity when preceding pages retire.
      # Removing the selected page chooses the next page, or the previous last page.
      # @param values [Hash] this viewer's property overrides under the store monitor
      # @param component [Component] validated delivered component
      # @param previous [Component, nil] previously delivered component with the same identity
      # @return [void]
      # @api private
      def reconcile_tabs!(values, component, previous)
        return unless component.props[:headers]

        field = [component.cid, :selected]
        index = values.fetch(field, component.props[:selected] || 0)
        values[field] = Contract.remap_tab_index(previous&.props&.[](:headers), component.props[:headers], index, component.props[:names].length)
      end

      # Removes only identities retired from this table; another viewer's choices are untouched.
      # @param values [Hash] this attachment's overrides, under the store lock
      # @param component [Component] replacement table
      # @param previous [Component, nil] previously delivered table, for new-row defaults
      # @return [void]
      # @api private
      def reconcile_table!(values, component, previous)
        props, cid = component.props, component.cid
        keys = props[:rows].map { |row| row[:key] }
        selected = values.fetch([cid, :selected], props[:selected] || []) & keys
        selected = [] if props[:selection] == 'none'
        selected = selected.first(1) unless props[:selection] == 'multi'
        selected = keys.first(1) if props[:selection] == 'browse' && selected.empty?
        values[[cid, :selected]] = selected
        initial = props[:expanded] || props[:rows].select { |row| row[:expanded] }.map { |row| row[:key] }
        previous_keys = previous&.props&.fetch(:rows, [])&.map { |row| row[:key] } || []
        # New identities receive their defaults; retained rows keep the viewer's choice.
        values[[cid, :expanded]] = (values.fetch([cid, :expanded], initial) & keys) | (initial & (keys - previous_keys))
        cursor = values.fetch([cid, :cursor], props[:cursor] || {})
        cursor = {} unless keys.include?(cursor[:row])
        columns = props[:columns].map { |column| column[:key] }
        cursor = cursor.reject { |name, value| name == :column && !columns.include?(value) }
        values[[cid, :cursor]] = cursor
      end
    end
  end
end
