# frozen_string_literal: true

require "active_agent/schema_generator"

module ActiveAgent
  # Generates a bounded, enumerable set of read-only tools from an
  # ActiveRecord model.
  #
  # An agent given only generic tools (fetch_url, web_search, calculate) has
  # nothing to call when asked a question about the host application's own
  # data, so it answers from the prompt and invents the rest. SchemaTools
  # closes that gap: a host declares which columns of a model an agent may
  # filter on and which it may read back, and gets a fixed roster of
  # function-calling tools it can hand to a provider.
  #
  # @example Declaring a tool set
  #   class TicketTools < ActiveAgent::SchemaTools
  #     model Ticket
  #     filterable :client, :assignee, :status
  #     returns :id, :subject, :status, :due_date
  #     scope { |actor| TicketPolicy::Scope.new(actor, Ticket).resolve }
  #   end
  #
  #   TicketTools.tool_definitions.map { |d| d[:name] }
  #   # => ["find_tickets", "count_tickets", "get_ticket"]
  #
  #   TicketTools.call("find_tickets", actor: current_user, status: "open")
  #   # => { results: [{ id: 1, subject: "...", ... }], count: 1, truncated: false }
  #
  # = Design properties
  #
  # * **Allowlist-gated.** Only columns passed to {.filterable} may appear in a
  #   filter and only columns passed to {.returns} are ever read back. An
  #   undeclared column is *rejected*, not dropped — silently ignoring an
  #   unknown filter would answer a narrower question than the model asked
  #   while looking like a success, which is how a model ends up confidently
  #   reporting the unfiltered set. Rejecting is also what keeps the boundary
  #   real: without it a model could filter on +users.password_digest+ one
  #   character at a time and read a secret out of the row counts.
  #
  # * **Fixed roster, generated at boot.** Tools are built with +define_method+
  #   at declaration time rather than resolved through +method_missing+,
  #   because every consumer needs to *enumerate* the roster before any call
  #   happens: the dashboard lists available tools, MCP +tools/list+ must
  #   answer without being told a name first, and evals assert on an expected
  #   +tools:+ set. A +method_missing+ design can answer "do you respond to
  #   this?" but cannot answer "what is there?".
  #
  # * **Bounded results.** A +find_*+ with no filters would otherwise select
  #   the whole table into a prompt. Every query is capped and says so via a
  #   +truncated+ flag, so the model can tell "these are all of them" from
  #   "these are the first #{DEFAULT_LIMIT}".
  #
  # * **Authorization is the host's seam, not ours.** {.scope} takes a block
  #   receiving the caller's actor and returning a relation; the generated
  #   tools query through it. SchemaTools does not know what an actor is and
  #   deliberately does not try to authorize — hosts have Pundit, CanCan, or
  #   nothing, and a framework guess would be either wrong or in the way.
  #   Omitting +scope+ runs unscoped, which is a legitimate choice for a
  #   single-tenant or already-trusted context.
  class SchemaTools
    # Default number of rows a find_* tool returns when the caller does not
    # ask for a specific limit.
    DEFAULT_LIMIT = 25

    # Ceiling on rows a single find_* call may return, regardless of what the
    # model passes as +limit+. A model that wants "all of them" will happily
    # ask for 10_000; this is what stops that from becoming the prompt.
    MAX_LIMIT = 100

    # Column types a range comparison is offered for. Strings and booleans
    # are deliberately absent: a lexical `>` on a name column answers a
    # question nobody asked.
    RANGE_FILTERABLE_TYPES = %i[date datetime time integer float decimal].freeze

    # The range-filterable types whose bound must be a number, and the
    # strings accepted as one ("42", "-3.5").
    NUMERIC_TYPES = %i[integer float decimal].freeze
    NUMERIC_BOUND = /\A-?\d+(?:\.\d+)?\z/

    # The comparison operators a range filter may use, mapped to the Arel
    # predicate that builds them. Names are the ones models reach for
    # unprompted (`before`/`after` for dates, `lt`/`gte` for numbers), so a
    # reasonable guess resolves instead of erroring.
    RANGE_OPERATORS = {
      "before" => :lt, "after" => :gt,
      "lt" => :lt, "lte" => :lteq, "gt" => :gt, "gte" => :gteq,
      "on_or_before" => :lteq, "on_or_after" => :gteq
    }.freeze

    # Asks whether a column holds a value at all: `{ "present" => false }` is
    # IS NULL, `{ "present" => true }` IS NOT NULL. A nil filter value cannot
    # ask it, because nil means "no filter" (models send null for the
    # optional parameters they leave out), so without this "tickets with no
    # assignee" or "requests not yet approved" has no filter that says so.
    PRESENCE_OPERATOR = "present"

    # Column names that look like they hold a credential. The schema tools
    # generator never suggests one, and the dashboard never lets one be
    # chosen: reading one back would hand a model a credential, and
    # filtering on one leaks it a character at a time through the row
    # counts.
    SECRET_COLUMNS = /password|digest|token|secret|api_key|otp|encrypted|ssn/i

    # Heads a file `active_agent:schema_tools --managed` wrote. The
    # dashboard rewrites and removes only tools files that carry it, so
    # deleting the line hands the file back to whoever edits it.
    MANAGED_MARKER = "Managed by the ActiveAgent dashboard"

    # Raised when a tool call names a column outside the declared allowlists,
    # or is otherwise outside the declared boundary.
    class UnpermittedAttribute < ArgumentError; end

    # Raised when a class declares tools without first declaring a model.
    class MissingModel < StandardError; end

    class << self
      # Declares (or reads) the ActiveRecord class these tools expose.
      #
      # Calling this with a model is what triggers tool generation, so it must
      # come before {.filterable} / {.returns} in the class body.
      #
      # @param klass [Class, nil] an ActiveRecord class, or nil to read
      # @return [Class] the declared model
      def model(klass = nil)
        return @model if klass.nil?

        unless defined?(ActiveRecord::Base) && klass < ActiveRecord::Base
          raise ArgumentError, "#{klass} is not an ActiveRecord class"
        end

        @model = klass
        define_tools!
        @model
      end

      # Declares the only columns that may be used as filters.
      #
      # Association names are accepted and resolved to their foreign key, so a
      # host can write +filterable :client+ rather than leaking +client_id+
      # into the tool signature the model sees.
      #
      # @param names [Array<Symbol, String>] column or belongs_to association names
      # @return [Array<Symbol>] the resolved filterable column names
      def filterable(*names)
        return @filterable || [] if names.empty?

        @filterable = names.flatten.map { |name| resolve_column!(name) }
        define_tools!
        @filterable
      end

      # Declares the only columns that may be read back.
      #
      # @param names [Array<Symbol, String>] column names
      # @return [Array<Symbol>] the declared return columns
      def returns(*names)
        return @returns || [] if names.empty?

        @returns = names.flatten.map { |name| resolve_column!(name) }
        define_tools!
        @returns
      end

      # Registers the host's authorization seam.
      #
      # The block receives the actor passed to {.call} and must return an
      # ActiveRecord relation. It is called on every tool invocation rather
      # than memoized, because the relation depends on the actor and a cached
      # one would serve the first caller's rows to the second.
      #
      # @yieldparam actor [Object] whatever the host passes as +actor:+
      # @yieldreturn [ActiveRecord::Relation]
      # @return [Proc, nil]
      # Scopes reads through the host's policy for this model, found by name:
      # Reservation -> ReservationPolicy::Scope, called as
      # `Scope.new(actor, model).resolve`.
      #
      #   class ReservationTools < ActiveAgent::SchemaTools
      #     model Reservation
      #     scope_by_policy
      #   end
      #
      # Opt-in rather than automatic: silently scoping a class that declared no
      # scope would change what an existing tool returns, and a host may run
      # its authorization somewhere other than a Pundit-shaped policy.
      #
      # Raises if the policy cannot be found, so a typo or a missing policy
      # fails at declaration rather than quietly reading the whole table.
      def scope_by_policy(policy = nil, method: :resolve)
        raise MissingModel, "Declare `model` before `scope_by_policy`." unless @model

        resolved = policy || "#{@model.name}Policy::Scope".safe_constantize
        if resolved.nil?
          raise ArgumentError,
            "No policy found for #{@model.name}. Expected #{@model.name}Policy::Scope, " \
            "or pass one: `scope_by_policy MyScope`."
        end

        model_class = @model
        scope { |actor| resolved.new(actor, model_class).public_send(method) }
      end

      def scope(&block)
        return @scope unless block

        @scope = block
      end

      # Runtime-defined tool classes, keyed by model name. A definition built
      # by {.define} replaces the previous one for its model, so a registry
      # that is rebuilt on every change — from a table, from a dashboard
      # edit — holds one class per model rather than one per rebuild.
      #
      # @return [Hash{String => Class}]
      def registry
        @registry ||= {}
      end

      # Builds a tool class from a declaration rather than from a file:
      #
      #   ActiveAgent::SchemaTools.define(Reservation,
      #     filterable: %i[status guest_id],
      #     returns: %i[id status guest_id arrives_on],
      #     policy: true)   # ReservationPolicy::Scope, as scope_by_policy would
      #
      # The class behaves exactly as a file-defined one — same roster, same
      # allowlists, same +call+ — and is named "<Model>Tools" for logs and
      # telemetry. It is marked runtime-built so discovery does not read it
      # back out of +descendants+ (where every class ever built stays until
      # collected), and registered under its model, replacing whatever the
      # registry held: that is what keeps a rebuild from accumulating classes
      # (#441). +scope:+ takes a lambda or proc receiving the actor; +policy:+
      # resolves the model's policy by name; neither means unscoped, as for a
      # file-defined class.
      #
      # @param model [Class] an ActiveRecord class
      # @param filterable [Array<Symbol, String>]
      # @param returns [Array<Symbol, String>]
      # @param scope [Proc, nil]
      # @param policy [Boolean, Class] true for the conventional policy, or the policy class
      # @param name [String, nil] the class name, "<Model>Tools" by default
      # @return [Class]
      def define(model, filterable: [], returns: [], scope: nil, policy: false, name: nil)
        klass = Class.new(self)
        klass.instance_variable_set(:@runtime, true)
        class_name = name || "#{model.name}Tools"
        klass.define_singleton_method(:name) { class_name }
        klass.model(model)
        klass.filterable(*filterable) if filterable.present?
        klass.returns(*returns) if returns.present?
        klass.scope_by_policy(policy == true ? nil : policy) if policy
        klass.scope(&scope) if scope

        registry[model.name] = klass
      end

      # Drops the runtime definition for +model+; discovery stops offering it.
      #
      # @param model [Class, String]
      # @return [Class, nil] the class that was registered
      def undefine(model)
        registry.delete(model.respond_to?(:name) ? model.name : model.to_s)
      end

      # Whether this class was built by {.define} rather than loaded from a
      # file. Discovery reads runtime classes from {.registry}, never from
      # +descendants+, so a superseded one is not offered twice.
      #
      # @return [Boolean]
      def runtime?
        @runtime == true
      end

      # The full, fixed tool roster in provider function-calling format.
      #
      # @return [Array<Hash>] tool definitions with :name, :description, :parameters
      def tool_definitions
        definitions = (@tool_definitions || {}).deep_dup

        if %i[string text uuid].include?(identifier_type)
          definitions.fetch("get_#{resource_name}").dig(:parameters, :properties, :id)[:type] = "string"
        end

        definitions.values
      end

      # @return [Array<String>] the names of every generated tool
      def tool_names
        (@tool_definitions || {}).keys
      end

      # @param name [String, Symbol]
      # @return [Boolean] whether this class generated a tool by that name
      def tool?(name)
        (@tool_definitions || {}).key?(name.to_s)
      end

      # Invokes a generated tool by name.
      #
      # Mirrors the dashboard toolbox contract: boundary violations come back
      # as +{ error: ... }+ rather than raising, so a model that guesses a
      # column name gets a correction it can act on instead of killing the
      # run. Genuine programming errors are left to raise.
      #
      # @param name [String, Symbol] the tool name
      # @param actor [Object, nil] passed through to the {.scope} block
      # @param arguments [Hash] tool arguments
      # @return [Hash] the tool result, or +{ error: String }+
      def call(name, actor: nil, **arguments)
        return { error: "Unknown tool: #{name}" } unless tool?(name)

        public_send(name, actor: actor, **arguments)
      rescue UnpermittedAttribute, MissingModel => e
        { error: e.message }
      rescue ArgumentError => e
        { error: "Invalid arguments for #{name}: #{e.message}" }
      end

      # Subclasses get their own declarations rather than sharing the
      # parent's — a roster inherited by reference would let one tool class's
      # allowlist silently widen another's.
      def inherited(subclass)
        super
        subclass.instance_variable_set(:@model, @model)
        subclass.instance_variable_set(:@filterable, (@filterable || []).dup)
        subclass.instance_variable_set(:@returns, (@returns || []).dup)
        subclass.instance_variable_set(:@scope, @scope)
        subclass.instance_variable_set(:@tool_definitions, (@tool_definitions || {}).deep_dup)
      end

      # Resolves the relation a tool queries through.
      #
      # @api private
      def relation_for(actor)
        raise MissingModel, "No model declared. Call `model MyModel` first." unless @model

        return @model.all unless @scope

        relation = @scope.arity.zero? ? @scope.call : @scope.call(actor)
        raise ArgumentError, "scope block must return an ActiveRecord::Relation" unless relation.respond_to?(:where)

        relation
      end

      # Validates and normalizes a filter hash against the allowlist.
      #
      # A filter value is normally matched for equality. A Hash value instead
      # declares a range — `{ "before" => "2026-01-01" }`, `{ "gte" => 10 }` —
      # and may carry two bounds at once to express a window, or asks whether
      # the column is set at all (`{ "present" => false }`).
      #
      # @api private
      # @raise [UnpermittedAttribute] if any key is not declared filterable,
      #   or a range names an operator that does not exist
      def permitted_filters!(arguments)
        filters = arguments.each_with_object({}) do |(key, value), memo|
          next if value.nil?

          column = key.to_sym
          unless filterable.include?(column)
            raise UnpermittedAttribute,
              "`#{key}` is not a filterable attribute. Allowed filters: #{filterable.join(", ")}"
          end

          validate_enum_value!(column, value)

          memo[column] = value
        end

        filters
      end

      # Splits filters into equality pairs and range predicates.
      #
      # Kept separate from {.permitted_filters!} because the two halves are
      # applied differently: equality goes to `where(hash)`, ranges have to be
      # built through Arel.
      #
      # @api private
      # @return [Array(Hash, Array<Arel::Nodes::Node>)]
      def partition_filters!(filters)
        equality = {}
        ranges   = []

        filters.each do |column, value|
          if value.is_a?(Hash)
            ranges.concat(range_predicates!(column, value))
          else
            equality[column] = value
          end
        end

        [ equality, ranges ]
      end

      # Builds Arel predicates for one column's range hash.
      #
      # Rails silently turns `where(col: { "before" => x })` into `col = NULL`,
      # which matches nothing and reports zero rather than failing — the worst
      # outcome for an agent, which reads it as a truthful empty answer. So an
      # unknown operator is rejected loudly here instead, and so is anything
      # else that would answer without filtering as asked: an empty object
      # (no condition at all), a comparison on a column not offered the range
      # form, and a bound the column's type cannot read.
      #
      # @api private
      # @raise [UnpermittedAttribute] on an empty range, an unknown operator,
      #   a column that is not range-filterable, or an unreadable bound
      def range_predicates!(column, value)
        if value.empty?
          raise UnpermittedAttribute,
            "The range object for `#{column}` names no comparison. " \
            "Use one of: #{[ *RANGE_OPERATORS.keys, PRESENCE_OPERATOR ].join(", ")}"
        end

        arel = @model.arel_table[column]
        type = @model.type_for_attribute(column)

        value.map do |operator, operand|
          next presence_predicate!(column, arel, operand) if operator.to_s == PRESENCE_OPERATOR

          predicate = RANGE_OPERATORS[operator.to_s]
          unless predicate
            raise UnpermittedAttribute,
              "`#{operator}` is not a valid comparison for `#{column}`. " \
              "Allowed comparisons: #{[ *RANGE_OPERATORS.keys, PRESENCE_OPERATOR ].join(", ")}"
          end

          unless range_filterable?(column)
            raise UnpermittedAttribute,
              "`#{column}` cannot be compared as a range. " \
              "Match it by an exact value, or ask {\"#{PRESENCE_OPERATOR}\": true|false}"
          end

          arel.public_send(predicate, range_bound!(column, type, operand))
        end
      end

      # Casts a range bound to the column's type, refusing one it cannot read.
      #
      # ActiveModel casts what it cannot read to nil for a date or time
      # (`published_at < NULL`, which matches nothing) and to 0 for a number
      # ("thirty".to_i), so either would answer a question the model did
      # not ask. A number column therefore takes only a number or a numeric
      # string.
      #
      # @api private
      # @raise [UnpermittedAttribute] on a bound the column's type cannot read
      def range_bound!(column, type, operand)
        bound = type.cast(operand)
        readable = NUMERIC_TYPES.include?(type.type) ? numeric_bound?(operand) : !bound.nil?
        return bound if readable

        raise UnpermittedAttribute,
          "#{operand.inspect} is not a valid `#{column}` to compare against"
      end

      # @api private
      def numeric_bound?(operand)
        operand.is_a?(Numeric) || (operand.is_a?(String) && operand.match?(NUMERIC_BOUND))
      end

      # Builds IS NULL / IS NOT NULL for `{ "present" => ... }`.
      #
      # Only true and false (or their strings) are accepted: anything else
      # would have to be guessed into one of the two, and a wrong guess
      # answers the opposite question.
      #
      # @api private
      # @raise [UnpermittedAttribute] on any other operand
      def presence_predicate!(column, arel, operand)
        case operand.to_s
        when "true" then arel.not_eq(nil)
        when "false" then arel.eq(nil)
        else
          raise UnpermittedAttribute,
            "`#{PRESENCE_OPERATOR}` for `#{column}` takes true or false, not #{operand.inspect}"
        end
      end

      # A value outside a Rails enum reaches `where` as an unmatched name and
      # returns zero rows — the same silent-nothing that {.range_predicates!}
      # rejects for an unknown operator, and just as bad here: an agent reads
      # "0 tickets under review" as a fact rather than a mistyped filter.
      #
      # The range form is not offered on an enum (see {.range_filterable?}), so
      # a Hash here is a filter that cannot mean anything.
      #
      # @api private
      # @raise [UnpermittedAttribute] on a value the enum does not define
      def validate_enum_value!(column, value)
        values = enum_values_for(column)
        return if values.blank?

        if value.is_a?(Hash)
          # Whether it is set at all is a question an enum can answer.
          return if value.keys.map(&:to_s) == [ PRESENCE_OPERATOR ]

          raise UnpermittedAttribute,
            "`#{column}` is an enum and cannot be compared as a range. " \
            "Allowed values: #{values.keys.join(", ")}, or {\"#{PRESENCE_OPERATOR}\": true|false}"
        end

        # An Array is an IN filter, which `where` silently narrows to its
        # defined members just as it drops a lone undefined one.
        Array(value).each do |member|
          # The schema offers names only, so an integer here came from a
          # model ignoring it. Accepted anyway: it is unambiguous, and a host
          # calling the tool directly in Ruby reasonably passes the backing
          # value.
          next if values.key?(member.to_s) || values.value?(member)

          raise UnpermittedAttribute,
            "`#{member}` is not a valid `#{column}`. Allowed values: #{values.keys.join(", ")}"
        end
      end

      # Projects a record down to the declared return columns.
      #
      # The projection happens in SQL (+select+) as well as here, but the Ruby
      # side is what actually guarantees the boundary: a +scope+ block that
      # ends in +includes+ or a raw +select+ can hand back a record carrying
      # more columns than were asked for.
      #
      # @api private
      def project(record)
        returns.index_with { |column| serialize_value(record.read_attribute(column)) }
      end

      private

      # Dates and times reach the model as text, not as Ruby objects, so
      # normalize them once here rather than letting each provider's JSON
      # encoder pick its own format.
      def serialize_value(value)
        case value
        when Time, DateTime, ActiveSupport::TimeWithZone then value.iso8601
        when Date then value.to_s
        else value
        end
      end

      # Maps a declared name onto a real column, accepting belongs_to
      # association names as a convenience for their foreign key.
      def resolve_column!(name)
        raise MissingModel, "Declare `model MyModel` before columns" unless @model

        column = name.to_sym
        return column if @model.column_names.include?(column.to_s)

        reflection = @model.reflect_on_association(column)
        if reflection&.belongs_to? && @model.column_names.include?(reflection.foreign_key.to_s)
          return reflection.foreign_key.to_sym
        end

        raise UnpermittedAttribute, "`#{name}` is not a column on #{@model.name}"
      end

      # Builds the fixed tool roster.
      #
      # Re-run after each declaration so the definitions always reflect the
      # current allowlists; the class body calls this two or three times
      # during load and then never again.
      def define_tools!
        return unless @model

        @tool_definitions = {}

        define_find_tool
        define_count_tool
        define_get_tool
      end

      # Parameter schemas come from SchemaGenerator rather than a local type
      # map, so a column's type, format, and enum (from an inclusion
      # validator) are described the same way they are everywhere else in the
      # framework.
      def filter_properties
        return {} if filterable.empty?

        schema = ActiveAgent::SchemaGenerator::Builder.json_schema_from_model(
          @model, include_id: true
        )
        properties = schema[:schema][:properties]

        filterable.index_with do |column|
          next enum_property(column) if enum_column?(column)

          scalar = (properties[column] || { type: "string" }).deep_dup
          range_filterable?(column) ? with_range_form(column, scalar) : scalar
        end
      end

      # A Rails enum is declared on the model, not through the inclusion
      # validator SchemaGenerator reads, so without this a `status` column
      # reaches the model as a bare integer: no labels, no constraint. The
      # names are the model's own API (`Ticket.open`, `status: "open"`), so
      # they are what the tool offers.
      #
      # @api private
      def enum_property(column)
        { type: "string", enum: enum_values_for(column).keys, description: "#{column.to_s.humanize} field" }
      end

      # @api private
      def enum_column?(column)
        enum_values_for(column).present?
      end

      # @api private
      def enum_values_for(column)
        @model.defined_enums[column.to_s] || {}
      end

      # Dates, times and numbers are the columns a question like "overdue" or
      # "more than 10" actually needs a comparison on.
      #
      # An enum is backed by an integer but is not ordered in any sense a
      # question can use: `status > 1` is an artefact of declaration order, so
      # offering the range form on one invites a meaningless filter that still
      # returns a confident count.
      def range_filterable?(column)
        return false if enum_column?(column)

        RANGE_FILTERABLE_TYPES.include?(@model.type_for_attribute(column).type)
      end

      # Offers a column as either a scalar (equality) or a range object.
      #
      # Without this the range form works but is undiscoverable: a model shown
      # only `{type: "string", format: "date"}` has no way to know it may ask
      # for `before`, and answers date questions with an equality match or no
      # filter at all.
      #
      # A nullable column's range object also takes `present`, so "has no
      # due date" is asked in the same shape as "due before Friday". It is
      # offered only here, on the columns that already carry an object form,
      # rather than wrapping every nullable string and enum in one; a call
      # may still send it for any filterable column.
      def with_range_form(column, scalar)
        operand = scalar.slice(:type, :format)
        nullable = @model.columns_hash[column.to_s]&.null
        properties = RANGE_OPERATORS.keys.index_with { operand.dup }
        properties[PRESENCE_OPERATOR] = { type: "boolean" } if nullable

        description = [ scalar[:description], "Accepts an exact value, or a range object such as " \
          "{\"before\": ...} / {\"gte\": ...} (#{RANGE_OPERATORS.keys.join(", ")})." ]
        description << "{\"#{PRESENCE_OPERATOR}\": false} matches records where it is empty (null), " \
          "{\"#{PRESENCE_OPERATOR}\": true} where it is set." if nullable

        {
          description: description.compact.join(" "),
          anyOf: [
            scalar.except(:description),
            { type: "object", properties: properties, additionalProperties: false }
          ]
        }
      end

      # Providers accept only letters, digits, "_" and "-" in a tool name, so
      # Billing::Invoice is "billing_invoice" rather than "billing/invoice".
      def resource_name
        @model.name.underscore.tr("/", "_")
      end

      def collection_name
        resource_name.pluralize
      end

      def define_find_tool
        name = "find_#{collection_name}"
        filters = filter_properties

        register_tool(
          name,
          description: "Find #{collection_name.humanize.downcase} matching the given filters. " \
                       "Returns at most #{MAX_LIMIT} records with these fields: #{returns.join(", ")}.",
          properties: filters.merge(
            limit: {
              type: "integer",
              description: "Maximum records to return (default #{DEFAULT_LIMIT}, max #{MAX_LIMIT})"
            }
          ),
          required: []
        )

        define_singleton_method(name) do |actor: nil, limit: nil, **arguments|
          equality, ranges = partition_filters!(permitted_filters!(arguments))
          capped = normalize_limit(limit)

          relation = ranges.reduce(relation_for(actor).where(equality)) { |rel, p| rel.where(p) }
          # One extra row distinguishes "exactly at the limit" from "more than
          # the limit", without a second COUNT query.
          records = relation.limit(capped + 1).to_a
          truncated = records.size > capped

          {
            results: records.first(capped).map { |record| project(record) },
            count: [ records.size, capped ].min,
            truncated: truncated
          }
        end
      end

      def define_count_tool
        name = "count_#{collection_name}"

        register_tool(
          name,
          description: "Count #{collection_name.humanize.downcase} matching the given filters.",
          properties: filter_properties,
          required: []
        )

        define_singleton_method(name) do |actor: nil, **arguments|
          equality, ranges = partition_filters!(permitted_filters!(arguments))
          relation = ranges.reduce(relation_for(actor).where(equality)) { |rel, p| rel.where(p) }

          { count: relation.count }
        end
      end

      # Tool declarations can be loaded before the database or table exists.
      def identifier_type
        @model.type_for_attribute(:id).type if @model&.table_exists?
      rescue ActiveRecord::ConnectionNotEstablished, ActiveRecord::NoDatabaseError
        nil
      end

      def define_get_tool
        name = "get_#{resource_name}"

        register_tool(
          name,
          description: "Fetch a single #{resource_name.humanize.downcase} by id. " \
                       "Returns these fields: #{returns.join(", ")}.",
          properties: {
            id: { type: "integer", description: "The record id" }
          },
          required: [ "id" ]
        )

        define_singleton_method(name) do |actor: nil, id: nil|
          return { error: "id is required" } if id.nil?

          # find_by through the scoped relation, not find: a record the actor
          # cannot see must read as "not found", never as a 404-vs-403 signal
          # the model could use to probe for existence.
          record = relation_for(actor).find_by(id: id)
          return { error: "No #{resource_name} found with id #{id}" } unless record

          project(record)
        end
      end

      def register_tool(name, description:, properties:, required:)
        @tool_definitions[name] = {
          name: name,
          description: description,
          parameters: {
            type: "object",
            properties: properties,
            required: required
          }
        }
      end

      # Clamp rather than reject an oversized limit: a model asking for 1000
      # rows wants as many as it can get, and an error would just make it ask
      # again. The truncated flag tells it what actually happened.
      def normalize_limit(limit)
        return DEFAULT_LIMIT if limit.nil?

        value = Integer(limit)
        return DEFAULT_LIMIT if value <= 0

        [ value, MAX_LIMIT ].min
      end
    end
  end
end
