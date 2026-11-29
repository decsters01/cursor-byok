//! Configures the local application proxy.
use std::{net::SocketAddr, sync::Arc};

use hudsucker::{
    certificate_authority::RcgenAuthority,
    hyper::{header, http::StatusCode, Method, Request, Response, Uri},
    rustls::crypto::aws_lc_rs,
    Body, HttpContext, HttpHandler, Proxy, RequestOrResponse,
};
use tokio::{net::TcpListener, sync::oneshot, task::JoinHandle};

use parking_lot::RwLock;

use crate::{
    api::cursor::proxy::UPSTREAM_URL_HEADER, cursor::services::tab::is_tab_path, store::TabMode,
    Error, Result,
};

use super::ca::LoadedCa;

#[derive(Default)]
pub struct ProxyRuntime {
    url: Option<String>,
    port: Option<u16>,
    stop: Option<oneshot::Sender<()>>,
    task: Option<JoinHandle<()>>,
}

impl ProxyRuntime {
    pub fn running(&self) -> bool {
        self.task.as_ref().is_some_and(|task| !task.is_finished())
    }
    pub fn url(&self) -> Option<String> {
        self.running().then(|| self.url.clone()).flatten()
    }
    pub fn port(&self) -> Option<u16> {
        if self.running() {
            self.port
        } else {
            None
        }
    }

    pub async fn start(
        &mut self,
        backend: SocketAddr,
        ca: LoadedCa,
        requested_port: u16,
        tab_mode: Arc<RwLock<TabMode>>,
    ) -> Result<(String, u16)> {
        if let Some(url) = self.url() {
            return Ok((url, self.port.unwrap_or_default()));
        }
        let listener = bind_proxy_listener(requested_port).await?;
        let address = listener.local_addr()?;
        let (stop, done) = oneshot::channel();
        let authority = RcgenAuthority::new(ca.issuer, 1_000, aws_lc_rs::default_provider());
        let proxy = Proxy::builder()
            .with_listener(listener)
            .with_ca(authority)
            .with_rustls_connector(aws_lc_rs::default_provider())
            .with_http_handler(CursorRelay { backend, tab_mode })
            .with_graceful_shutdown(async move {
                let _ = done.await;
            })
            .build()
            .map_err(|error| Error::Store(format!("build Cursor proxy: {error}")))?;
        self.stop = Some(stop);
        self.url = Some(format!("http://{address}"));
        self.port = Some(address.port());
        self.task = Some(tokio::spawn(async move {
            if let Err(error) = proxy.start().await {
                tracing::error!(%error, "Cursor proxy stopped unexpectedly");
            }
        }));
        Ok((self.url.clone().unwrap(), address.port()))
    }

    pub async fn stop(&mut self) {
        if let Some(stop) = self.stop.take() {
            let _ = stop.send(());
        }
        if let Some(task) = self.task.take() {
            let _ = tokio::time::timeout(std::time::Duration::from_secs(5), task).await;
        }
        self.url = None;
        self.port = None;
    }
}

async fn bind_proxy_listener(requested_port: u16) -> Result<TcpListener> {
    let requested = SocketAddr::from(([127, 0, 0, 1], requested_port));
    match TcpListener::bind(requested).await {
        Ok(listener) => Ok(listener),
        Err(error) if requested_port != 0 => {
            tracing::warn!(%requested, %error, "configured proxy port unavailable; selecting a random port");
            Ok(TcpListener::bind("127.0.0.1:0").await?)
        }
        Err(error) => Err(error.into()),
    }
}

#[derive(Clone)]
struct CursorRelay {
    backend: SocketAddr,
    tab_mode: Arc<RwLock<TabMode>>,
}

impl CursorRelay {
    /// Local rewrite for MITM’d Cursor-host requests (incl. Remote SSH / api5).
    fn route_request(&self, mut request: Request<Body>) -> Request<Body> {
        let original = request.uri().clone();
        let route_locally = is_cursor_host(original.host().unwrap_or_default())
            && (should_route_locally(original.path(), *self.tab_mode.read())
                || !is_tab_path(original.path()));
        if route_locally {
            if let Ok(value) = original.to_string().parse() {
                request.headers_mut().insert(UPSTREAM_URL_HEADER, value);
            }
            let path = original
                .path_and_query()
                .map(|value| value.as_str())
                .unwrap_or("/");
            if let Ok(uri) = format!("http://{}{}", self.backend, path).parse::<Uri>() {
                *request.uri_mut() = uri;
            }
        }
        request
    }
}

impl HttpHandler for CursorRelay {
    async fn handle_request(
        &mut self,
        _ctx: &HttpContext,
        request: Request<Body>,
    ) -> RequestOrResponse {
        let original = request.uri().clone();
        if request.method() == Method::CONNECT {
            return request.into();
        }
        if let Some(status) = local_stub_status(original.path()) {
            let mut response = Response::new(Body::empty());
            *response.status_mut() = status;
            response.headers_mut().insert(
                header::CONTENT_LENGTH,
                header::HeaderValue::from_static("0"),
            );
            if original.path().starts_with("/aiserver.v1.")
                || original.path().starts_with("/agent.v1.")
            {
                response.headers_mut().insert(
                    header::CONTENT_TYPE,
                    header::HeaderValue::from_static("application/grpc"),
                );
            }
            tracing::info!(
                path = %original.path(),
                status = status.as_u16(),
                "local stub: external-only path answered locally, upstream blocked"
            );
            return RequestOrResponse::Response(response);
        }
        self.route_request(request).into()
    }

    async fn should_intercept_connect(
        &mut self,
        _ctx: &HttpContext,
        request: &Request<Body>,
    ) -> bool {
        request.uri().authority().is_some_and(|authority| {
            let host = authority.host();
            !crate::network::is_loopback_host(host) && is_cursor_host(host)
        })
    }

    async fn should_intercept_tls(
        &mut self,
        _ctx: &HttpContext,
        hello: hudsucker::rustls::server::ClientHello<'_>,
    ) -> bool {
        hello
            .server_name()
            .is_some_and(|host| !crate::network::is_loopback_host(host) && is_cursor_host(host))
    }
}

pub fn is_cursor_host(host: &str) -> bool {
    let host = host.trim_end_matches('.').to_ascii_lowercase();
    matches!(host.as_str(), "api2.cursor.sh" | "api3.cursor.sh") || host.ends_with(".cursor.sh")
}

/// Paths the official upstream deterministically rejects (404/400) for
/// accounts without the corresponding cloud features. Kept in sync with the
/// observed upstream answers; answered locally by `CursorRelay` so these
/// requests never leave the machine.
fn local_stub_status(path: &str) -> Option<StatusCode> {
    let stub = match path {
        "/agent/v1/run" => StatusCode::NOT_FOUND,
        "/aiserver.v1.BackgroundComposerService/MintAgentStoreToken"
        | "/aiserver.v1.BackgroundComposerService/ListPrivateWorkers"
        | "/aiserver.v1.BackgroundComposerService/ListEnvironments"
        | "/aiserver.v1.BackgroundComposerService/ListBackgroundComposers" => {
            StatusCode::BAD_REQUEST
        }
        "/aiserver.v1.FileSyncService/FSSyncFile" => StatusCode::NOT_FOUND,
        "/ws-reachability-probe" => StatusCode::NOT_FOUND,
        _ => return None,
    };
    Some(stub)
}

fn is_local_path(path: &str) -> bool {
    matches!(
        path,
        "/agent.v1.AgentService/RunSSE"
            | "/aiserver.v1.BidiService/BidiAppend"
            | "/aiserver.v1.AiService/AvailableDocs"
            | "/aiserver.v1.DashboardService/GetEffectiveUserPlugins"
            | "/aiserver.v1.DashboardService/GetUserPrivacyMode"
            | "/agent.v1.AgentService/UpdateConversationMetadata"
            | "/aiserver.v1.AiService/GetServerConfig"
            | "/aiserver.v1.ServerConfigService/GetServerConfig"
            | "/aiserver.v1.AiService/AvailableModels"
            | "/agent.v1.AgentService/GetUsableModels"
            | "/aiserver.v1.AiService/GetUsableModels"
            | "/agent.v1.AgentService/GetDefaultModelForCli"
            | "/aiserver.v1.AiService/GetDefaultModelForCli"
            | "/aiserver.v1.AiService/GetDefaultModel"
            | "/aiserver.v1.AiService/GetDefaultModelNudgeData"
            | "/aiserver.v1.AuthService/GetEmail"
            | "/aiserver.v1.AuthService/GetUserMeta"
            | "/aiserver.v1.DashboardService/GetMe"
            | "/aiserver.v1.DashboardService/GetTeams"
            | "/aiserver.v1.DashboardService/GetUserProfile"
            | "/aiserver.v1.DashboardService/GetCurrentPeriodUsage"
            | "/aiserver.v1.DashboardService/GetUsageLimitStatusAndActiveGrants"
            | "/aiserver.v1.AiService/KnowledgeBaseAdd"
            | "/aiserver.v1.AiService/KnowledgeBaseList"
            | "/aiserver.v1.AiService/KnowledgeBaseUpdate"
            | "/aiserver.v1.AiService/KnowledgeBaseRemove"
            | "/aiserver.v1.AiService/FetchRelevantKnowledgeForConversation"
            | "/aiserver.v1.AiService/WriteGitCommitMessage"
            | "/aiserver.v1.NetworkService/IsConnected"
            | "/aiserver.v1.AnalyticsService/BootstrapStatsig"
            | "/auth/full_stripe_profile"
            | "/auth/stripe_profile"
    )
}

fn should_route_locally(path: &str, tab_mode: TabMode) -> bool {
    is_local_path(path) || (is_tab_path(path) && tab_mode != TabMode::Direct)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn agent_transport_and_commit_routes_stay_together_in_every_tab_mode() {
        for mode in [TabMode::Public, TabMode::Direct, TabMode::Custom] {
            for path in [
                "/agent.v1.AgentService/RunSSE",
                "/aiserver.v1.BidiService/BidiAppend",
                "/agent.v1.AgentService/GetUsableModels",
                "/aiserver.v1.AiService/AvailableModels",
                "/aiserver.v1.AiService/WriteGitCommitMessage",
                "/aiserver.v1.NetworkService/IsConnected",
            ] {
                assert!(should_route_locally(path, mode), "{path}: {mode:?}");
            }
            assert!(!should_route_locally("/unmanaged.Service/Call", mode));
        }
    }

    #[test]
    fn knowledge_and_global_rule_routes_are_served_locally() {
        for path in [
            "/aiserver.v1.AiService/KnowledgeBaseAdd",
            "/aiserver.v1.AiService/KnowledgeBaseList",
            "/aiserver.v1.AiService/KnowledgeBaseUpdate",
            "/aiserver.v1.AiService/KnowledgeBaseRemove",
            "/aiserver.v1.AiService/FetchRelevantKnowledgeForConversation",
        ] {
            assert!(is_local_path(path), "{path}");
        }
    }

    #[test]
    fn tab_and_file_sync_follow_the_selected_mode() {
        for path in crate::cursor::services::tab::TAB_PATHS {
            assert!(should_route_locally(path, TabMode::Public), "{path}");
            assert!(should_route_locally(path, TabMode::Custom), "{path}");
            assert!(!should_route_locally(path, TabMode::Direct), "{path}");
        }
    }

    #[test]
    fn cursor_agent_hosts_are_intercepted_without_matching_unrelated_domains() {
        for host in [
            "api2.cursor.sh",
            "api3.cursor.sh",
            "api5.cursor.sh",
            "agent.api5.cursor.sh",
            "agentn.api5.cursor.sh",
            "API5.CURSOR.SH.",
        ] {
            assert!(is_cursor_host(host), "{host}");
        }
        for host in [
            "example.com",
            "cursor.sh.example.com",
            "notcursor.sh",
            "127.0.0.1",
            "",
        ] {
            assert!(!is_cursor_host(host), "{host}");
        }
    }

    #[test]
    fn relay_preserves_streaming_request_identity_and_original_url() {
        let backend: SocketAddr = "127.0.0.1:43123".parse().unwrap();
        let relay = CursorRelay {
            backend,
            tab_mode: Arc::new(RwLock::new(TabMode::Direct)),
        };
        for path in [
            "/agent.v1.AgentService/RunSSE",
            "/aiserver.v1.BidiService/BidiAppend",
        ] {
            let original = format!("https://agent.api5.cursor.sh{path}?request_id=ssh-test");
            let request = Request::post(&original)
                .header("content-type", "application/connect+proto")
                .header("x-parent-request-id", "parent-request")
                .header("x-parent-agent-tool-call-id", "parent-tool")
                .body(Body::from(vec![0u8, 0, 0, 0, 3, 1, 2, 3]))
                .unwrap();
            let request = relay.route_request(request);
            assert_eq!(
                request.uri().authority().unwrap().as_str(),
                backend.to_string()
            );
            assert_eq!(request.uri().path(), path);
            assert_eq!(request.uri().query(), Some("request_id=ssh-test"));
            assert_eq!(request.headers()[UPSTREAM_URL_HEADER], original);
            assert_eq!(request.headers()["x-parent-request-id"], "parent-request");
            assert_eq!(
                request.headers()["x-parent-agent-tool-call-id"],
                "parent-tool"
            );
        }
    }

    #[tokio::test]
    async fn occupied_proxy_port_selects_a_new_loopback_port() {
        let occupied = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let actual = bind_proxy_listener(occupied.local_addr().unwrap().port())
            .await
            .unwrap();
        assert_eq!(
            actual.local_addr().unwrap().ip(),
            std::net::Ipv4Addr::LOCALHOST
        );
        assert_ne!(
            actual.local_addr().unwrap().port(),
            occupied.local_addr().unwrap().port()
        );
    }

    #[test]
    fn cursor_cli_transport_and_model_metadata_routes_stay_local() {
        for path in [
            "/aiserver.v1.AiService/GetServerConfig",
            "/aiserver.v1.ServerConfigService/GetServerConfig",
            "/agent.v1.AgentService/GetDefaultModelForCli",
            "/aiserver.v1.AiService/GetDefaultModelForCli",
            "/aiserver.v1.AiService/GetDefaultModel",
            "/aiserver.v1.AiService/GetDefaultModelNudgeData",
            "/aiserver.v1.AiService/AvailableDocs",
            "/aiserver.v1.DashboardService/GetEffectiveUserPlugins",
            "/aiserver.v1.DashboardService/GetUserPrivacyMode",
            "/aiserver.v1.AuthService/GetUserMeta",
            "/agent.v1.AgentService/UpdateConversationMetadata",
            "/auth/full_stripe_profile",
            "/auth/stripe_profile",
        ] {
            assert!(is_local_path(path), "{path} must not reach Cursor upstream");
        }
    }
}
