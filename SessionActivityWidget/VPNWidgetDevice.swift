//
//  VPNWidgetDevice.swift
//  SessionActivityWidget
//

import UIKit

enum VPNWidgetDevice {
    static var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }
}
