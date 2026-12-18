# frozen_string_literal: true

module Rampsend
  # A Hash with string keys that also answers to symbol keys (h[:id] == h["id"]).
  class IndifferentHash < Hash
    def self.deep(value)
      case value
      when Hash
        value.each_with_object(new) { |(k, v), h| h.store(k.to_s, deep(v)) }
      when Array
        value.map { |v| deep(v) }
      else
        value
      end
    end

    def [](key)
      super(key.is_a?(Symbol) ? key.to_s : key)
    end

    def fetch(key, *args, &block)
      super(key.is_a?(Symbol) ? key.to_s : key, *args, &block)
    end

    def key?(key)
      super(key.is_a?(Symbol) ? key.to_s : key)
    end
    alias include? key?
    alias has_key? key?
    alias member? key?

    def dig(key, *rest)
      value = self[key]
      rest.empty? || value.nil? ? value : value.dig(*rest)
    end
  end
end
