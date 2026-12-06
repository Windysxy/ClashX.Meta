//
//  SidebarItem.swift
//  ClashX Dashboard
//
//

import Cocoa
import SwiftUI

enum SidebarItem: String, Identifiable, CaseIterable {
    var id: String {
        self.rawValue
    }
    
	case overview = "Overview"
	case nodes = "Nodes"
	case traffic = "Traffic"
	case vps = "VPS"
	case quota = "AI Quota"
	case proxies = "Proxies"
	case rules = "Rules"
	case conns = "Conns"
	case config = "Config"
	case logs = "Logs"
    
    var icon: String {
        switch self {
        case .overview:
            "chart.bar.xaxis"
		case .nodes:
			"server.rack"
		case .traffic:
			"chart.pie.fill"
		case .vps:
			"cloud.fill"
		case .quota:
			"sparkles"
		case .proxies:
			"globe.asia.australia"
		case .rules:
			"waveform.and.magnifyingglass"
        case .conns:
            "app.connected.to.app.below.fill"
        case .config:
            "slider.horizontal.3"
        case .logs:
            "wand.and.stars.inverse"
        }
    }
}
