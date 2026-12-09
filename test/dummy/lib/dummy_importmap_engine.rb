class DummyImportmapEngine < Rails::Railtie
  initializer "dummy_importmap.paths", before: "importmap" do |app|
    app.config.importmap.paths << Rails.root.join("config/importmap-engine.rb")
  end
end
