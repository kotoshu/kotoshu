# frozen_string_literal: true

module Kotoshu
  # Explainable edits (issue #526): an error taxonomy, the mapping from
  # grammar edits and rule IDs to classes, a per-document learner
  # report, and a local learner profile.
  #
  # The classes are a teaching aid derived from the model's edit labels
  # and the rule IDs; they are not a graded rubric.
  module Explain
    autoload :Taxonomy, "kotoshu/explain/taxonomy"
    autoload :Classifier, "kotoshu/explain/classifier"
    autoload :Edit, "kotoshu/explain/report"
    autoload :FrequencyWord, "kotoshu/explain/report"
    autoload :FrequencyReport, "kotoshu/explain/report"
    autoload :Report, "kotoshu/explain/report"
    autoload :Rarity, "kotoshu/explain/rarity"
    autoload :Analyzer, "kotoshu/explain/analyzer"
    autoload :ProfileWord, "kotoshu/explain/profile"
    autoload :ProfileRecord, "kotoshu/explain/profile"
    autoload :Profile, "kotoshu/explain/profile"
  end
end
