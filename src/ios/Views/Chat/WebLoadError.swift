//
//  WebLoadError.swift
//  Psyche
//

import Foundation
import SwiftUI
import WebKit

/// A normalized, user-facing description of a web navigation failure.
struct WebLoadError: Equatable {
    let title: String
    let message: String
    let systemImage: String
    /// The URL that failed, so a Retry can reload exactly it.
    let failedURL: URL?

    /// Build from a WebKit/Foundation navigation error.
    init?(error: Error, failedURL: URL? = nil) {
        let ns = error as NSError

        if ns.domain == NSURLErrorDomain, ns.code == NSURLErrorCancelled { return nil }
        if ns.domain == WKError.errorDomain, ns.code == 102 { return nil }

        let urlFromError = ns.userInfo[NSURLErrorFailingURLErrorKey] as? URL
        self.failedURL = urlFromError ?? failedURL

        let host = self.failedURL?.host
        switch (ns.domain, ns.code) {
        case (NSURLErrorDomain, NSURLErrorCannotFindHost),
             (NSURLErrorDomain, NSURLErrorDNSLookupFailed):
            title = AppLocalized("Cannot Open Page")
            message = host.map {
                AppLocalized("Psyche can’t open the page because it can’t find the server “\($0)”.")
            } ?? AppLocalized("Psyche can’t open the page because it can’t find the server.")
            systemImage = "wifi.exclamationmark"

        case (NSURLErrorDomain, NSURLErrorCannotConnectToHost):
            title = AppLocalized("Cannot Open Page")
            message = AppLocalized("Psyche can’t open the page because it can’t connect to the server.")
            systemImage = "wifi.exclamationmark"

        case (NSURLErrorDomain, NSURLErrorNotConnectedToInternet),
             (NSURLErrorDomain, NSURLErrorNetworkConnectionLost),
             (NSURLErrorDomain, NSURLErrorInternationalRoamingOff),
             (NSURLErrorDomain, NSURLErrorDataNotAllowed):
            title = AppLocalized("You Are Not Connected to the Internet")
            message = AppLocalized("The page couldn’t load because you’re not connected to the internet.")
            systemImage = "wifi.slash"

        case (NSURLErrorDomain, NSURLErrorTimedOut):
            title = AppLocalized("The Connection Timed Out")
            message = host.map {
                AppLocalized("The server “\($0)” took too long to respond.")
            } ?? AppLocalized("The server took too long to respond.")
            systemImage = "clock.badge.exclamationmark"

        case (NSURLErrorDomain, NSURLErrorSecureConnectionFailed),
             (NSURLErrorDomain, NSURLErrorServerCertificateHasBadDate),
             (NSURLErrorDomain, NSURLErrorServerCertificateUntrusted),
             (NSURLErrorDomain, NSURLErrorServerCertificateHasUnknownRoot),
             (NSURLErrorDomain, NSURLErrorServerCertificateNotYetValid),
             (NSURLErrorDomain, NSURLErrorClientCertificateRejected),
             (NSURLErrorDomain, NSURLErrorClientCertificateRequired):
            title = AppLocalized("This Connection Is Not Private")
            message = host.map {
                AppLocalized("Psyche can’t verify the identity of the server “\($0)”.")
            } ?? AppLocalized("Psyche can’t verify the identity of the server.")
            systemImage = "lock.slash"

        case (NSURLErrorDomain, NSURLErrorUnsupportedURL),
             (NSURLErrorDomain, NSURLErrorBadURL):
            title = AppLocalized("Cannot Open Page")
            message = AppLocalized("The address isn’t valid.")
            systemImage = "exclamationmark.triangle"

        default:
            title = AppLocalized("Cannot Open Page")
            message = host.map {
                AppLocalized("A problem occurred loading “\($0)”.")
            } ?? AppLocalized("A problem occurred while loading this page.")
            systemImage = "exclamationmark.triangle"
        }
    }
}

/// Centered Safari-style error card shown over a blank WKWebView, with Retry.
struct WebLoadErrorOverlay: View {
    let error: WebLoadError
    let onRetry: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            PsycheIconView(systemName: error.systemImage, size: 44, fallbackWeight: .regular)
                .foregroundStyle(.secondary)
            Text(error.title)
                .font(.headline)
                .multilineTextAlignment(.center)
            Text(error.message)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Button(action: onRetry) {
                PsycheLabel(AppLocalized("Try Again"), icon: .refresh, iconSize: 15)
                    .font(.subheadline.weight(.medium))
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.regular)
            .padding(.top, 2)
        }
        .padding(28)
        .frame(maxWidth: 360)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.background)
    }
}
