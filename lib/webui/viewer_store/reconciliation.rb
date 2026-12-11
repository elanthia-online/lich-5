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
          attachment.render = render
          attachment.delivered_generation = render.generation
          record_replay_identities!(attachment, render)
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

      # Keeps the identity of every replayable control in this render, so a stale
      # event can be checked against the control the user actually saw.
      # Requires the store mutex.
      # @param attachment [Attachment] viewer receiving the render
      # @param render [Page::Render] render just recorded for the viewer
      # @return [void]
      # @api private
      def record_replay_identities!(attachment, render)
        identities = attachment.replay_identities
        identities[render.generation] = replay_identities(render.tree)
        identities.delete(identities.keys.min) while identities.size > REPLAY_IDENTITY_GENERATIONS
      end

      # Identifies each replayable control by what decides which control an ID
      # names. An unkeyed component takes the count of unkeyed siblings before it
      # as its ID (TreeBuilder#component), so inserting or removing one gives its
      # ID to a neighbour. The identity is the control's type and label, plus the
      # type and label of the unkeyed siblings before each unkeyed step of its
      # path. Keyed steps add nothing: a key does not move. Mirrors
      # controlIdentity in app.js.
      # @param tree [Component] delivered page tree
      # @return [Hash{String => Array}] frozen identities keyed by component ID
      # @api private
      def replay_identities(tree)
        identities = {}
        pending = [[tree, nil]]
        until pending.empty?
          node, context = pending.pop
          # Linked lists ([head, rest]) share their tails, so a long run of
          # unkeyed siblings costs one pair each, not a copy of everything before.
          before = nil
          node.children.each do |child|
            keyed = !child.props[:key].nil?
            child_context = keyed ? context : [before, context].freeze
            identities[child.cid] = [child.type, child.props[:label], child_context].freeze if REPLAY_IDENTITY_TYPES.include?(child.type)
            pending << [child, child_context] unless child.children.empty?
            before = [[child.type, child.props[:label]].freeze, before].freeze unless keyed
          end
        end
        identities.freeze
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
