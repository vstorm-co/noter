//! The HTTP face of the store: who may ask, sizes and status codes.

use std::{sync::Arc, time::Duration};

use axum::{
    Json, Router,
    body::Bytes,
    extract::{DefaultBodyLimit, FromRequest, Path, Request, State},
    http::{HeaderMap, StatusCode, header::AUTHORIZATION},
    response::{IntoResponse, Response},
    routing::{delete, get, post, put},
};
use noter_sync_protocol::{
    AppendRecord, CreateVault, DeleteObjects, ErrorBody, ErrorCode, MAX_MESSAGE_BYTES, MAX_OBJECT_BYTES, ObjectId,
    ObjectIds, OpenPairing, PairingId, PairingOpened, PairingToken, PublicKey, PutHead, SIGNUP_HEADER, VaultId, Vaults,
    authorized,
};
use serde::{Serialize, de::DeserializeOwned};
use subtle::ConstantTimeEq as _;
use tower::limit::GlobalConcurrencyLimitLayer;
use tower_http::timeout::TimeoutLayer;

use crate::store::{Failure, Mail, Outcome, Store, now_ms};

/// Each request holds at most one object in memory.
const AT_ONCE: usize = 32;
const SLOWEST: Duration = Duration::from_secs(150);
const MAX_MAIL_BYTES: usize = 16 * 1024;

#[derive(Clone)]
pub struct App {
    pub store: Arc<Store>,
    pub signup_password: Arc<str>,
}

impl IntoResponse for Failure {
    fn into_response(self) -> Response {
        let code = match self {
            Self::Refused(code) => code,
            Self::Broken(detail) => {
                eprintln!("error: {detail}");
                ErrorCode::ServerFailure
            }
        };
        let status = match code {
            ErrorCode::BadRequest => StatusCode::BAD_REQUEST,
            ErrorCode::WrongClock => StatusCode::UNAUTHORIZED,
            ErrorCode::SignupRefused | ErrorCode::NotMember => StatusCode::FORBIDDEN,
            ErrorCode::VaultMissing
            | ErrorCode::ObjectMissing
            | ErrorCode::PairingMissing
            | ErrorCode::PairingWaiting => StatusCode::NOT_FOUND,
            ErrorCode::Overtaken | ErrorCode::PairingUsed => StatusCode::CONFLICT,
            ErrorCode::Full => StatusCode::INSUFFICIENT_STORAGE,
            ErrorCode::TooLarge => StatusCode::PAYLOAD_TOO_LARGE,
            ErrorCode::ServerFailure => StatusCode::INTERNAL_SERVER_ERROR,
        };
        (status, Json(ErrorBody { error: code })).into_response()
    }
}

/// A request whose signature holds. The body is read whole, because the signature covers it.
struct Signed {
    key: PublicKey,
    body: Bytes,
}

impl<S: Send + Sync> FromRequest<S> for Signed {
    type Rejection = Failure;

    async fn from_request(request: Request, state: &S) -> Result<Self, Failure> {
        let (method, path) = (request.method().clone(), request.uri().path().to_owned());
        let header = request.headers().get(AUTHORIZATION).and_then(|value| value.to_str().ok()).map(str::to_owned);
        let header = header.ok_or(ErrorCode::NotMember)?;
        let body = Bytes::from_request(request, state).await.map_err(|_| ErrorCode::TooLarge)?;
        let key = authorized(&header, method.as_str(), &path, now_ms(), &body)?;
        Ok(Self { key, body })
    }
}

impl Signed {
    fn read<T: DeserializeOwned>(&self) -> Outcome<T> {
        Ok(serde_json::from_slice(&self.body).map_err(|_| ErrorCode::BadRequest)?)
    }
}

/// Disk work outside the threads that serve the network.
async fn work<T: Send + 'static>(app: &App, job: impl FnOnce(&Store) -> Outcome<T> + Send + 'static) -> Outcome<T> {
    let store = Arc::clone(&app.store);
    tokio::task::spawn_blocking(move || job(&store)).await.map_err(|error| Failure::Broken(error.to_string()))?
}

/// The same for a vault, after checking that the signer is a member of it.
async fn member_work<T: Send + 'static>(
    app: &App,
    vault: &str,
    key: PublicKey,
    job: impl FnOnce(&Store, &VaultId) -> Outcome<T> + Send + 'static,
) -> Outcome<T> {
    let vault = VaultId::parse(vault).ok_or(ErrorCode::BadRequest)?;
    work(app, move |store| {
        store.require_member(&vault, &key)?;
        job(store, &vault)
    })
    .await
}

type Answer<T> = Outcome<Json<T>>;

async fn create(State(app): State<App>, headers: HeaderMap, signed: Signed) -> Answer<()> {
    let password = headers.get(SIGNUP_HEADER).map_or(&[][..], |value| value.as_bytes());
    // The time of the comparison says nothing about the password except its length.
    if !bool::from(password.ct_eq(app.signup_password.as_bytes())) {
        return Err(ErrorCode::SignupRefused.into());
    }
    let CreateVault { vault, record } = signed.read()?;
    work(&app, move |store| store.create_vault(&signed.key, &vault, &record)).await.map(Json)
}

async fn vaults(State(app): State<App>, signed: Signed) -> Answer<Vaults> {
    let vaults = work(&app, move |store| store.vaults_of(&signed.key)).await?;
    Ok(Json(Vaults { vaults }))
}

async fn state(
    State(app): State<App>,
    Path((vault, after)): Path<(String, u32)>,
    signed: Signed,
) -> Answer<impl Serialize> {
    member_work(&app, &vault, signed.key, move |store, vault| store.state(vault, after)).await.map(Json)
}

async fn append(State(app): State<App>, Path(vault): Path<String>, signed: Signed) -> Answer<()> {
    let AppendRecord { seq, record } = signed.read()?;
    member_work(&app, &vault, signed.key, move |store, vault| store.append_record(vault, seq, &record)).await.map(Json)
}

async fn head(State(app): State<App>, Path(vault): Path<String>, signed: Signed) -> Answer<()> {
    let PutHead { epoch, seq, head } = signed.read()?;
    member_work(&app, &vault, signed.key, move |store, vault| store.put_head(vault, epoch, seq, &head)).await.map(Json)
}

async fn missing(State(app): State<App>, Path(vault): Path<String>, signed: Signed) -> Answer<ObjectIds> {
    let ObjectIds { ids } = signed.read()?;
    let ids = member_work(&app, &vault, signed.key, move |store, vault| store.missing(vault, &ids)).await?;
    Ok(Json(ObjectIds { ids }))
}

async fn idle(State(app): State<App>, Path(vault): Path<String>, signed: Signed) -> Answer<ObjectIds> {
    let ids = member_work(&app, &vault, signed.key, Store::idle).await?;
    Ok(Json(ObjectIds { ids }))
}

async fn delete_objects(State(app): State<App>, Path(vault): Path<String>, signed: Signed) -> Answer<()> {
    let DeleteObjects { seq, ids } = signed.read()?;
    member_work(&app, &vault, signed.key, move |store, vault| store.delete_objects(vault, seq, &ids)).await.map(Json)
}

async fn delete_vault(State(app): State<App>, Path(vault): Path<String>, signed: Signed) -> Answer<()> {
    member_work(&app, &vault, signed.key, Store::delete_vault).await.map(Json)
}

async fn put_object(State(app): State<App>, Path((vault, id)): Path<(String, String)>, signed: Signed) -> Answer<()> {
    let id = ObjectId::parse(&id).ok_or(ErrorCode::BadRequest)?;
    member_work(&app, &vault, signed.key, move |store, vault| store.put_object(vault, &id, &signed.body))
        .await
        .map(Json)
}

async fn get_object(
    State(app): State<App>,
    Path((vault, id)): Path<(String, String)>,
    signed: Signed,
) -> Outcome<Vec<u8>> {
    let id = ObjectId::parse(&id).ok_or(ErrorCode::BadRequest)?;
    member_work(&app, &vault, signed.key, move |store, vault| store.get_object(vault, &id)).await
}

async fn pair(State(app): State<App>, Path(vault): Path<String>, signed: Signed) -> Answer<PairingOpened> {
    let OpenPairing { id, token_hash } = signed.read()?;
    let opened = member_work(&app, &vault, signed.key, move |store, vault| store.open_pairing(vault, &id, &token_hash));
    Ok(Json(PairingOpened { expires_ms: opened.await? }))
}

/// Which mailbox, side and token a request is for. A device that is not a member yet has nothing but the token.
fn mailbox(id: &str, side: &str, headers: &HeaderMap) -> Outcome<(PairingId, Mail, PairingToken)> {
    let token = headers.get(AUTHORIZATION).and_then(|value| value.to_str().ok()?.strip_prefix("Bearer "));
    let side = match side {
        "request" => Mail::Request,
        "response" => Mail::Response,
        _ => return Err(ErrorCode::BadRequest.into()),
    };
    let id = PairingId::parse(id).ok_or(ErrorCode::BadRequest)?;
    Ok((id, side, token.and_then(PairingToken::parse).ok_or(ErrorCode::PairingMissing)?))
}

async fn get_mail(
    State(app): State<App>,
    Path((id, side)): Path<(String, String)>,
    headers: HeaderMap,
) -> Outcome<Vec<u8>> {
    let (id, side, token) = mailbox(&id, &side, &headers)?;
    work(&app, move |store| store.get_mail(&id, &token, side)).await
}

async fn put_mail(
    State(app): State<App>,
    Path((id, side)): Path<(String, String)>,
    headers: HeaderMap,
    message: Bytes,
) -> Answer<()> {
    let (id, side, token) = mailbox(&id, &side, &headers)?;
    work(&app, move |store| store.put_mail(&id, &token, side, &message)).await.map(Json)
}

pub fn router(app: App) -> Router {
    let limit = DefaultBodyLimit::max;
    Router::new()
        .route("/v1/vaults", post(create).get(vaults))
        .route("/v1/vaults/{vault}", delete(delete_vault))
        .route("/v1/vaults/{vault}/state/{after}", get(state))
        .route("/v1/vaults/{vault}/records", post(append))
        .route("/v1/vaults/{vault}/head", put(head))
        .route("/v1/vaults/{vault}/missing", post(missing))
        .route("/v1/vaults/{vault}/idle", get(idle))
        .route("/v1/vaults/{vault}/delete", post(delete_objects))
        .route("/v1/vaults/{vault}/pairings", post(pair))
        .route("/v1/vaults/{vault}/objects/{id}", get(get_object).put(put_object).layer(limit(MAX_OBJECT_BYTES)))
        .route("/v1/pairings/{id}/{side}", get(get_mail).put(put_mail).layer(limit(MAX_MAIL_BYTES)))
        .route("/health", get(|| async { "ok" }))
        .layer(limit(MAX_MESSAGE_BYTES))
        .layer(GlobalConcurrencyLimitLayer::new(AT_ONCE))
        .layer(TimeoutLayer::with_status_code(StatusCode::REQUEST_TIMEOUT, SLOWEST))
        .with_state(app)
}
