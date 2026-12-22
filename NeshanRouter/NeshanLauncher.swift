import Foundation
import UIKit
import CoreLocation

enum NeshanLauncher {
    static func isNeshanInstalled() -> Bool {
        guard let url = URL(string: "neshan://") else { return false }
        return UIApplication.shared.canOpenURL(url)
    }

    static func buildRouteURL(
        origin: CLLocationCoordinate2D?,
        destination: CLLocationCoordinate2D,
        vehicle: VehicleType
    ) -> URL? {
        let dLat = String(format: "%.6f", destination.latitude)
        let dLng = String(format: "%.6f", destination.longitude)
        var query = "destination=\(dLat),\(dLng)&vehicle=\(vehicle.rawValue)"
        if let origin {
            let oLat = String(format: "%.6f", origin.latitude)
            let oLng = String(format: "%.6f", origin.longitude)
            query = "origin=\(oLat),\(oLng)&" + query
        }
        return URL(string: "neshan://?" + query)
    }

    @MainActor
    static func openRoute(
        origin: CLLocationCoordinate2D?,
        destination: CLLocationCoordinate2D,
        vehicle: VehicleType,
        completion: ((Bool) -> Void)? = nil
    ) {
        guard let url = buildRouteURL(origin: origin, destination: destination, vehicle: vehicle) else {
            completion?(false)
            return
        }
        UIApplication.shared.open(url, options: [:]) { success in
            completion?(success)
        }
    }
}
