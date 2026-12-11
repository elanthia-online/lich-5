# frozen_string_literal: true

module Lich
  module WebUI
    class ViewerStore
      # Properties a viewer can change (contract scope :viewer, in any component).
      # They never enter a content digest. app.js VIEWER_PROPERTIES lists the
      # same names.
      VIEWER_PROPERTIES = Contract.schemas.each_value.flat_map do |schema|
        schema[:properties].select { |_name, definition| definition[:scope] == :viewer }.keys
      end.uniq.freeze

      # Aligns two sibling sequences the way a diff aligns lines, and reports
      # only what every longest alignment agrees on. Mirrors alignSiblings in
      # app.js.
      module SiblingAlignment
        # Upper bound on the cells one alignment may compute. A larger change
        # aligns nothing, so every control in it is refused rather than guessed.
        CELL_LIMIT = 4_000_000

        module_function

        # Aligns +earlier+ with +later+. An element is followed when every
        # longest common subsequence matches it, and always to the same element.
        # An element that no longest alignment matches (its content changed, or
        # it was removed or added) is paired by position only inside a stretch
        # between followed elements that holds the same number of such elements
        # on both sides; anything else is not followed.
        # @param earlier [Array<Integer>] step digests of the earlier siblings
        # @param later [Array<Integer>] step digests of the later siblings
        # @return [Array<Integer, nil>] index in +later+ for each earlier sibling, or nil
        def map(earlier, later)
          return Array.new(earlier.length) { |index| index } if earlier == later

          matched = longest_matches(earlier, later)
          return Array.new(earlier.length) unless matched

          followed, old_used, new_used = matched
          pair_gaps!(followed, old_used, new_used)
          followed
        end

        # Pairs, by position, the elements no longest alignment matches, inside
        # each stretch between followed elements that holds as many on both
        # sides and nothing that some alignment matches.
        # @return [void]
        def pair_gaps!(followed, old_used, new_used)
          anchors = followed.each_index.select { |index| followed[index] }
          [[-1, -1], *anchors.map { |index| [index, followed[index]] }, [followed.length, new_used.length]].each_cons(2) do |(old_from, new_from), (old_to, new_to)|
            next unless old_to - old_from == new_to - new_from
            next if (old_from + 1...old_to).any? { |index| old_used[index] } || (new_from + 1...new_to).any? { |index| new_used[index] }

            (old_from + 1...old_to).each { |index| followed[index] = new_from + index - old_from }
          end
        end

        # Longest common subsequences of the two sequences, computed in a band
        # around the diagonal that widens until it holds every longest one (an
        # alignment drifting k diagonals away needs at least k edits).
        # @return [Array(Array, Array, Array), nil] the partner every longest
        #   alignment gives each earlier element (or nil), and whether some
        #   longest alignment matches each earlier and each later element; nil
        #   past CELL_LIMIT
        def longest_matches(earlier, later)
          width = [8, (earlier.length - later.length).abs].max
          loop do
            return if (2 * width + 1) * (earlier.length + 1) > CELL_LIMIT

            result = banded(earlier, later, width)
            return result if result

            width *= 2
          end
        end

        # One banded pass; nil when an edit script within the band is longer
        # than the band, so a longest alignment may lie outside it.
        # @return [Array(Array, Array, Array), nil]
        def banded(earlier, later, width)
          n = earlier.length
          m = later.length
          forward = band(n, m, width) { |i, j| earlier[i - 1] == later[j - 1] }
          length = forward[n][m - n + width]
          return if n + m - (2 * length) > width

          backward = band(n, m, width, reverse: true) { |i, j| earlier[i] == later[j] }
          at = ->(table, i, j) { (j - i).abs <= width && j.between?(0, m) ? table[i][j - i + width] : -1 }
          followed = Array.new(n)
          old_used = Array.new(n, false)
          new_used = Array.new(m, false)
          n.times do |i|
            partners = []
            skipped = -1
            ([i - width, 0].max..[i + width + 1, m].min).each do |j|
              skipped = [skipped, at.(forward, i, j) + at.(backward, i + 1, j)].max
              next unless j < m && earlier[i] == later[j] && at.(forward, i, j) + 1 + at.(backward, i + 1, j + 1) == length

              partners << j
              new_used[j] = true
            end
            old_used[i] = !partners.empty?
            followed[i] = partners.first if partners.length == 1 && skipped < length
          end
          [followed, old_used, new_used]
        end

        # Longest-common-subsequence lengths for prefixes (or, with +reverse+,
        # suffixes) of the two sequences, for cells within +width+ diagonals;
        # cells outside the band read as -1.
        # @return [Array<Array<Integer>>] rows by earlier index, columns by diagonal offset
        def band(n, m, width, reverse: false)
          table = Array.new(n + 1) { Array.new((2 * width) + 1, -1) }
          rows = reverse ? n.downto(0) : 0.upto(n)
          rows.each do |i|
            columns = ([i - width, 0].max..[i + width, m].min).to_a
            (reverse ? columns.reverse : columns).each do |j|
              edge = reverse ? (i == n || j == m) : (i.zero? || j.zero?)
              table[i][j - i + width] = if edge
                                          0
                                        else
                                          step = reverse ? 1 : -1
                                          diagonal = table[i + step][j - i + width]
                                          best = [cell(table, i + step, j, width, m), cell(table, i, j + step, width, m)].max
                                          diagonal >= 0 && yield(i, j) ? [best, diagonal + 1].max : best
                                        end
            end
          end
          table
        end

        # @return [Integer] the cell, or -1 outside the table or the band
        def cell(table, i, j, width, m)
          return -1 if i.negative? || i >= table.length || j.negative? || j > m || (j - i).abs > width

          table[i][j - i + width]
        end
      end

      # The shape of one delivered tree, kept per generation to find a control
      # of one tree in a later one (#locate). It holds, for each component, its
      # parent, its children, a digest of its step (a keyed child's ID segment;
      # an unkeyed child's whole visible content), its type and label, and its
      # place: at every level from the page down, the steps of the siblings
      # before it and its own. A place is unique in its tree; a value set aside
      # for a vanished control returns only to a control at the same place.
      ControlIdentities = Data.define(:root, :parent_by_cid, :children_by_cid, :index_by_cid, :step_by_cid, :sign_by_cid,
                                      :place_by_cid, :cid_by_place) do
        # Finds where a control of an earlier tree is in this one, by aligning
        # its siblings, then its parent's siblings and so on up to the page
        # (SiblingAlignment.map). A keyed step aligns only with its own key. An
        # unkeyed step aligns with the sibling that every longest alignment of
        # the siblings' content gives it; one whose content changed is paired by
        # position, with the same type and label, only where nothing around it is
        # ambiguous.
        #
        # A stale event (+strict+) also needs, at every level, its neighbours
        # still there: in a flat list, the line a control followed is what tells
        # rows apart, so a vanished neighbour could mean it now belongs to the
        # next row. Values do not, so an error line removed next to a field keeps
        # its typed text.
        #
        # Without keys, two things cannot be told apart: look-alikes that match
        # in every visible way trading places, and a row replaced by a different
        # one in the same place with nothing else to align. Key controls that
        # stand for data.
        # @param earlier [ControlIdentities] shape of the earlier tree
        # @param cid [String] the control's ID in the earlier tree
        # @param strict [Boolean] require unchanged neighbours (stale events)
        # @return [String, nil] its ID here, or nil when gone or not distinguishable
        def locate(earlier, cid, strict: false)
          locator(earlier, strict: strict).call(cid)
        end

        # A memoizing #locate for many controls of the same earlier tree.
        # @param earlier [ControlIdentities] shape of the earlier tree
        # @param strict [Boolean] require unchanged neighbours (stale events)
        # @return [Proc] cid -> ID here, or nil
        def locator(earlier, strict: false)
          found = { earlier.root => root }
          alignments = {}
          walk = lambda do |cid|
            return found[cid] if found.key?(cid)

            parent = earlier.parent_by_cid[cid]
            target = parent && walk.call(parent)
            found[cid] = target && step(earlier, parent, target, cid, strict, alignments)
          end
          walk
        end

        private

        # The child of +target+ that +cid+, a child of +parent+ in +earlier+,
        # aligns with, or nil.
        # @return [String, nil]
        def step(earlier, parent, target, cid, strict, alignments)
          olds = earlier.children_by_cid[parent]
          news = children_by_cid[target]
          map = alignments[[parent, target]] ||= SiblingAlignment.map(olds.map { |old| earlier.step_by_cid[old] },
                                                                      news.map { |new| step_by_cid[new] })
          index = earlier.index_by_cid[cid]
          at = map[index]
          return unless at
          return if strict && ((index.positive? && !map[index - 1]) || (index + 1 < olds.length && !map[index + 1]))

          candidate = news[at]
          candidate if step_by_cid[candidate] == earlier.step_by_cid[cid] || sign_by_cid[candidate] == earlier.sign_by_cid[cid]
        end
      end

      private

      # Records the shape of a delivered tree (ControlIdentities): each
      # component's parent, children and position among them, the digest of
      # its step (a keyed child's ID segment, which never moves; an unkeyed
      # child's whole visible content, every property but VIEWER_PROPERTIES
      # throughout its subtree), its type and label, and its place. Unkeyed components take
      # positional IDs (TreeBuilder#component), so an inserted or removed
      # sibling hands an ID to a neighbour; ControlIdentities#locate aligns
      # content instead. Mirrors treeShape in app.js.
      # @param tree [Component] delivered page tree
      # @return [ControlIdentities] shape of the tree
      # @api private
      def control_identities(tree)
        digests = {}.compare_by_identity
        parents = {}
        children = {}
        indexes = {}
        steps = {}
        signs = {}
        places = { tree.cid => 0 }
        tree.each do |node|
          signs[node.cid] = [node.type, node.props[:label]].freeze
          children[node.cid] = node.children.map(&:cid).freeze
          before = 0
          node.children.each_with_index do |child, index|
            parents[child.cid] = node.cid
            indexes[child.cid] = index
            steps[child.cid] = child.props[:key].nil? ? [:content, identity_digest(child, digests)].hash : [:keyed, identity_segment(node, child)].hash
            places[child.cid] = [places[node.cid], before, steps[child.cid]].hash
            before = [before, steps[child.cid]].hash
          end
        end
        ControlIdentities.new(tree.cid, parents.freeze, children.freeze, indexes.freeze, steps.freeze, signs.freeze,
                              places.freeze, places.invert.freeze)
      end

      # A keyed step's own ID segment (its type and key, TreeBuilder#component),
      # which stays put when an unkeyed ancestor's position changes.
      # @param parent [Component] the step's parent
      # @param child [Component] the keyed step
      # @return [String] segment of the child's ID below its parent
      # @api private
      def identity_segment(parent, child)
        child.cid.delete_prefix("#{parent.cid}/")
      end

      # Digests a subtree's visible content: every property but those a viewer
      # can change (VIEWER_PROPERTIES), throughout the subtree.
      # @param node [Component] delivered component
      # @param digests [Hash] per-tree cache
      # @return [Integer] content digest
      # @api private
      def identity_digest(node, digests)
        digests[node] ||= [
          node.type, node.props.except(*VIEWER_PROPERTIES), node.children.map { |child| identity_digest(child, digests) }
        ].hash
      end
    end
  end
end
