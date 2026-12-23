use std::env;

use requeue_relay::{
    App, Config, R2, router,
    signin::{Apple, AppleKey, Google},
};

fn read(name: &str) -> Option<String> {
    env::var(name).ok().filter(|v| !v.is_empty())
}

#[tokio::main]
async fn main() {
    let port = read("PORT").unwrap_or("8790".into());
    let google = read("GOOGLE_CLIENT_ID").zip(read("GOOGLE_CLIENT_SECRET")).map(|(id, secret)| Google::new(id, secret));
    let apple = read("APPLE_KEY_ID").zip(read("APPLE_PRIVATE_KEY")).map(|(id, pem)| AppleKey {
        team: read("APPLE_TEAM_ID").unwrap_or("572NMYL3ZG".into()),
        id,
        pem,
    });
    let r2 = (|| {
        Some(R2 {
            endpoint: read("R2_ENDPOINT")?,
            bucket: read("R2_BUCKET")?,
            key: read("R2_ACCESS_KEY_ID")?,
            secret: read("R2_SECRET_ACCESS_KEY")?,
        })
    })();
    let app = App::new(Config {
        url: read("RELAY_URL").unwrap_or(format!("http://127.0.0.1:{port}")),
        folder: read("RELAY_DATA").unwrap_or("data".into()).into(),
        google,
        apple: Apple::new(read("APPLE_CLIENT_ID").unwrap_or("com.sudohnim.requeue".into()), apple),
        r2,
    })
    .unwrap_or_else(|e| panic!("the relay cannot start: {e:?}"));
    let host = read("RELAY_HOST").unwrap_or("127.0.0.1".into());
    let listener = tokio::net::TcpListener::bind(format!("{host}:{port}")).await.expect("the port is free");
    println!("relay on {host}:{port}, google: {}, apple key: {}", app.google.is_some(), app.apple.key.is_some());
    let sweeper = app.clone();
    tokio::spawn(async move {
        loop {
            if let Err(e) = sweeper.sweep().await {
                eprintln!("old content was not deleted: {e:?}");
            }
            tokio::time::sleep(std::time::Duration::from_secs(60)).await;
        }
    });
    let keeper = app.clone();
    tokio::spawn(async move {
        loop {
            if let Err(e) = keeper.backup().await {
                eprintln!("the database was not backed up: {e:?}");
            }
            tokio::time::sleep(std::time::Duration::from_secs(86400)).await;
        }
    });
    // Open event streams never end, so the process does not wait for them.
    tokio::select! {
        result = async { axum::serve(listener, router(app)).await } => result.expect("the server runs"),
        () = stop() => println!("relay stopped"),
    }
}

async fn stop() {
    let mut term = tokio::signal::unix::signal(tokio::signal::unix::SignalKind::terminate()).expect("signals work");
    tokio::select! {
        _ = term.recv() => {}
        _ = tokio::signal::ctrl_c() => {}
    }
}
