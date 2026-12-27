# frozen_string_literal: true

require_relative "line_break_data"

module Zaniah
  module Unicode
    # Where a line may end, by the rules of UAX #14.
    module LineBreak
      HARD = %i[BK CR LF NL].freeze
      LETTERS = %i[AL HL DC IA].freeze
      IDEOGRAPHS = %i[ID IP EB EM].freeze
      AKSARAS = %i[AK DC AS].freeze
      HANGUL = %i[JL JV JT H2 H3].freeze
      BEFORE_INITIAL_QUOTE = (HARD + %i[OP QU PI PF GL SP ZW]).freeze
      AFTER_FINAL_QUOTE = (HARD + %i[SP GL WJ CL QU PI PF CP EX IS SY ZW]).freeze
      BEFORE_WORD_HYPHEN = (HARD + %i[SP ZW CB GL]).freeze
      # Never at the start of a line, and never after an opening bracket.
      CLOSING = (HARD + %i[SP ZW WJ CL CP EX SY]).freeze
      ASCII = Array.new(128) do |point|
        range = LineBreakData::RANGES.find { |first, last, _, _| point.between?(first, last) }
        range ? range[2] : :AL
      end.freeze
      private_constant(*constants)

      module_function

      # Byte offsets after which a line may end, without the end of the text.
      # The block may give another class, and whether it is wide, for a character.
      def offsets(text, &override)
        classes, wide, joined, finish = units(text, override)
        numeric, regional, base = false, 0, -1 # LB25, LB30a, and the last unit before spaces.
        result = []
        classes.each_index do |index|
          if index.positive?
            result << finish[index - 1] if break_between?(classes, wide, joined, index, base, numeric, regional)
          end
          current = classes[index]
          numeric = current == :NU || numeric && (%i[SY IS].include?(current) || %i[CL CP].include?(current) && :closed)
          numeric = false if numeric == :closed && !%i[CL CP].include?(current)
          regional = current == :RI ? regional + 1 : 0
          base = index unless current == :SP
        end
        result
      end

      def line_class(point)
        return [ASCII[point], false] if point < 128

        range = LineBreakData::RANGES.bsearch { |_, last, _, _| last >= point }
        range && range[0] <= point ? [range[2], range[3]] : [:AL, false]
      end

      # Characters with the marks that follow them (LB9, LB10).
      def units(text, override)
        classes, wide, joined, finish = [], [], [], []
        offset = 0
        known = Hash.new { |hash, part| hash[part] = override&.call(part) || line_class(part.ord) }
        # A line never ends between two ASCII letters, so they count as one.
        text.scan(/[A-Za-z]+|./m) do |part|
          code, broad = known[part]
          offset += part.bytesize
          mark = code == :CM || code == :ZWJ
          if mark && classes.any? && !HARD.include?(classes.last) && !%i[SP ZW].include?(classes.last)
            finish[-1] = offset
            joined[-1] = code == :ZWJ
          else
            classes << (mark ? :AL : code)
            wide << (mark ? false : broad)
            joined << (code == :ZWJ)
            finish << offset
          end
        end
        [classes, wide, joined, finish]
      end

      def break_between?(classes, wide, joined, index, base, numeric, regional)
        left, right = classes[index - 1], classes[index]
        return !(left == :CR && right == :LF) if HARD.include?(left)
        return false if right == :SP || left == :AL && right == :AL && !joined[index - 1]
        return true if left == :ID && right == :ID && !joined[index - 1]
        return false if HARD.include?(right) || right == :ZW

        before_spaces = base.negative? ? nil : classes[base]
        return true if before_spaces == :ZW
        return false if joined[index - 1] || left == :WJ || left == :GL || CLOSING.include?(right)
        return false if right == :GL && !%i[SP HY HH].include?(left)
        return false if before_spaces == :OP
        return false if before_spaces == :PI && (base.zero? || BEFORE_INITIAL_QUOTE.include?(classes[base - 1]))

        following = classes[index + 1]
        return false if right == :PF && (following.nil? || AFTER_FINAL_QUOTE.include?(following))
        return left == :SP && following == :NU if right == :IS
        return false if right == :NS && %i[CL CP].include?(before_spaces)
        return false if right == :B2 && before_spaces == :B2
        return true if left == :SP

        previous = classes[index - 2] if index > 1
        return false if joins_quote?(left, right, wide, index, classes.length)
        return true if left == :CB || right == :CB
        return false if %i[HY HH].include?(left) && LETTERS.include?(right) && (previous.nil? || BEFORE_WORD_HYPHEN.include?(previous))
        return false if %i[BA HH HY NS].include?(right) || left == :BB
        return false if %i[HY HH].include?(left) && previous == :HL && right != :HL
        return false if left == :SY && right == :HL || right == :IN

        !joins?(left, right, previous, following, classes[index + 2], wide, index, numeric, regional)
      end

      def joins_quote?(left, right, wide, index, length)
        case right
        when :QU, :PF then return true
        when :PI then return true if !wide[index - 1] || index + 1 == length || !wide[index + 1]
        end
        case left
        when :QU, :PI then true
        when :PF then !wide[index] || index < 2 || !wide[index - 2]
        else false
        end
      end

      # LB23 to LB30b: numbers, words, Hangul, Brahmic syllables, flags, and emoji.
      def joins?(left, right, previous, following, after, wide, index, numeric, regional)
        case left
        when :AL, :HL, :DC, :IA
          return true if LETTERS.include?(right) || %i[NU PR PO].include?(right) || right == :OP && !wide[index]
          return true if left == :IA && right == :EM
          return true if left == :DC && (%i[VF VI].include?(right) || AKSARAS.include?(right) && following == :VF)
        when :NU
          return true if LETTERS.include?(right) || %i[NU PO PR].include?(right) || right == :OP && !wide[index]
        when :PR, :PO
          return true if LETTERS.include?(right) || right == :NU
          return true if right == :OP && (following == :NU || following == :IS && after == :NU)
          return true if left == :PR && (IDEOGRAPHS.include?(right) || HANGUL.include?(right))
        when :ID, :IP, :EB, :EM
          return true if right == :PO || right == :EM && %i[EB IP].include?(left)
        when :CP then return true if !wide[index - 1] && (LETTERS.include?(right) || right == :NU)
        when :HY then return true if right == :NU
        when :IS then return true if right == :NU || LETTERS.include?(right)
        when :JL then return true if %i[JL JV H2 H3].include?(right)
        when :JV, :H2 then return true if %i[JV JT].include?(right)
        when :JT, :H3 then return true if right == :JT
        when :AP then return true if AKSARAS.include?(right)
        when :AK, :AS then return true if %i[VF VI].include?(right) || AKSARAS.include?(right) && following == :VF
        when :VI then return true if AKSARAS.include?(previous) && %i[AK DC].include?(right)
        when :RI then return true if right == :RI && regional.odd?
        end
        return true if HANGUL.include?(left) && right == :PO

        numeric && (%i[PO PR].include?(right) || right == :NU && numeric != :closed)
      end
      private_class_method :units, :break_between?, :joins_quote?, :joins?
    end
  end
end
