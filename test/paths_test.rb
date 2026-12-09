require "test_helper"
require "importmap/paths"

class Importmap::PathsTest < ActiveSupport::TestCase
  test "builds paths with the default first and no duplicates" do
    default = Pathname.new("/app/config/importmap.rb")
    extra = Pathname.new("/app/config/importmap-extra.rb")

    assert_equal [default, extra], Importmap::Paths.normalize(default, [extra, default])
  end

  test "uses the default path when none are given" do
    assert_equal [Pathname.new("config/importmap.rb")], Importmap::Paths.normalize
  end
end
