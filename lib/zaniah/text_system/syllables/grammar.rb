# frozen_string_literal: true

module Zaniah
  module TextSystem
    class Syllables
      # Regular expressions over the categories of characters. Each category becomes one letter.
      class Grammar
        LETTERS = [*"A".."Z", *"a".."z"].freeze

        def initialize(categories, rules, clusters, joiners: nil)
          @letters = categories.each_with_index.to_h { |category, index| [category, LETTERS.fetch(index)] }
          rules = rules.each_with_object({}) { |(name, rule), all| all[name.to_s] = "(?:#{expand(rule, all)})" }
          @clusters = clusters.map { |type, *all| [type, all.map { |rule| Regexp.new("\\G(?:#{expand(rule, rules)})") }] }
          @joiners = joiners && Regexp.new("\\G(?:#{expand(joiners, rules)}){2,}")
        end

        def letter(category) = @letters.fetch(category)

        def type(number) = number < @clusters.length ? @clusters[number][0] : :other

        # The longest match counts, and the first rule among equals.
        def scan(letters)
          at = 0
          while at < letters.length
            if @joiners && (run = @joiners.match(letters, at))
              # Each joiner but the last stands alone. This keeps long runs fast.
              (at...run.end(0) - 1).each { |index| yield index..index, @clusters.length }
              at = run.end(0) - 1
            end
            finish, type = at, nil
            @clusters.each_with_index do |(_, patterns), index|
              patterns.each do |pattern|
                ending = pattern.match(letters, at)&.end(0)
                finish, type = ending, index if ending && ending > finish
              end
            end
            finish, type = at + 1, @clusters.length if finish == at
            yield at..finish - 1, type
            at = finish
          end
        end

        private

        def expand(rule, rules)
          rule.gsub("(", "(?:").gsub(/[A-Za-z][A-Za-z_]*/) { |name| rules[name] || @letters.fetch(name.to_sym) }.delete(" ")
        end
      end
    end
  end
end
