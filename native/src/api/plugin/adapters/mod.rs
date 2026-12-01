pub mod chart_provider;
pub mod content_importer;
pub mod content_resolver;
pub mod lyrics_provider;
pub mod search_suggestions;

pub use chart_provider::ChartProviderPluginAdapter;
pub use content_importer::ContentImporterPluginAdapter;
pub use content_resolver::ContentResolverPluginAdapter;
pub use lyrics_provider::LyricsProviderPluginAdapter;
pub use search_suggestions::SearchSuggestionPluginAdapter;

pub fn register_builtin_adapters(registrar: &mut crate::api::plugin::registrar::PluginRegistrar) {
	fn register_adapter<T: crate::api::plugin::types::PluginAdapter>(
		registrar: &mut crate::api::plugin::registrar::PluginRegistrar,
	) {
		let plugin_type = T::plugin_type();
		if let Err(err) = registrar.register_plugin(plugin_type, |name, path, engine| {
			Box::pin(T::create(name, path, engine))
		}) {
			tracing::error!(
				plugin_type = ?plugin_type,
				error = %err,
				"Failed to register plugin adapter"
			);
		}
	}

	register_adapter::<ContentResolverPluginAdapter>(registrar);
	register_adapter::<ChartProviderPluginAdapter>(registrar);
	register_adapter::<LyricsProviderPluginAdapter>(registrar);
	register_adapter::<SearchSuggestionPluginAdapter>(registrar);
	register_adapter::<ContentImporterPluginAdapter>(registrar);
}
