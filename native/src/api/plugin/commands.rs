
use crate::api::plugin::models::{
    AlbumDetails, ArtistDetails, ChartItem, ChartSummary, ImportCollectionSummary, ImportTrackItem,
    LyricsMatch, LyricsMetadata, MediaItem, PagedAlbums, PagedMediaItems, PagedTracks,
    PlaylistDetails, PluginLyrics, Section, StreamSource, Suggestion, Track, TrackMetadata,
    TrackSegment,
};

#[derive(Debug, serde::Serialize, serde::Deserialize)]
pub enum PluginRequest {
    ContentResolver(ContentResolverCommand),
    ChartProvider(ChartProviderCommand),
    LyricsProvider(LyricsProviderCommand),
    SearchSuggestionProvider(SearchSuggestionCommand),
    ContentImporter(ContentImporterCommand),
}

#[derive(Debug, serde::Serialize, serde::Deserialize)]
pub enum ContentResolverCommand {
    GetTrackDetails {
        id: String,
    },
    GetAlbumDetails {
        id: String,
    },
    GetArtistDetails {
        id: String,
    },
    GetPlaylistDetails {
        id: String,
    },
    GetStreams {
        id: String,
    },
    /// Links for saving a song, from the optional `get-downloads` export.
    GetDownloads {
        id: String,
    },
    /// Which optional exports the plugin has.
    GetCapabilities,
    Search {
        query: String,
        filter: ContentSearchFilter,
        page_token: Option<String>,
    },
    MoreAlbumTracks {
        id: String,
        page_token: String,
    },
    MoreArtistAlbums {
        id: String,
        page_token: String,
    },
    MorePlaylistTracks {
        id: String,
        page_token: String,
    },
    GetRadioTracks {
        id: String,
        page_token: Option<String>,
    },
    GetHomeSections,
    LoadMore {
        id: String,
        more_link: String,
    },
    GetSegmentsForTrack {
        id: String,
    },
}

#[derive(Debug, Clone, Copy, serde::Serialize, serde::Deserialize)]
pub enum ContentSearchFilter {
    All,
    Track,
    Album,
    Artist,
    Playlist,
}

#[derive(Debug, serde::Serialize, serde::Deserialize)]
pub enum ChartProviderCommand {
    GetCharts,
    GetChartDetails { id: String },
}

#[derive(Debug, serde::Serialize, serde::Deserialize)]
pub enum LyricsProviderCommand {
    GetLyrics {
        metadata: TrackMetadata,
    },
    Search {
        query: String,
    },
    GetLyricsById {
        id: String,
    },
}

#[derive(Debug, serde::Serialize, serde::Deserialize)]
pub enum SearchSuggestionCommand {
    GetSuggestions {
        query: String,
        limit: Option<u8>,
        include_entities: bool,
    },
    GetDefaultSuggestions {
        limit: Option<u8>,
        include_entities: bool,
    },
}

#[derive(Debug, serde::Serialize, serde::Deserialize)]
pub enum ContentImporterCommand {
    CanHandleUrl { url: String },
    GetCollectionInfo { url: String },
    GetTracks { url: String },
}

#[derive(serde::Serialize)]
#[serde(tag = "type", content = "data")]
pub enum PluginResponse {
    TrackDetails(Track),
    AlbumDetails(AlbumDetails),
    ArtistDetails(ArtistDetails),
    PlaylistDetails(PlaylistDetails),
    Streams(Vec<StreamSource>),
    /// `None` when the plugin has no `get-downloads` export.
    Downloads(Option<Vec<StreamSource>>),
    Capabilities { downloads: bool },
    Search(PagedMediaItems),
    MoreTracks(PagedTracks),
    MoreAlbums(PagedAlbums),
    HomeSections(Vec<Section>),
    LoadMoreItems(Vec<MediaItem>),
    Charts(Vec<ChartSummary>),
    ChartDetails(Vec<ChartItem>),
    Segments(Vec<TrackSegment>),
    LyricsResult(Option<(PluginLyrics, LyricsMetadata)>),
    LyricsSearchResults(Vec<LyricsMatch>),
    LyricsById(PluginLyrics, LyricsMetadata),
    Suggestions(Vec<Suggestion>),
    CanHandle(bool),
    CollectionInfo(ImportCollectionSummary),
    ImportTracks(Vec<ImportTrackItem>),
    Ack,
}
