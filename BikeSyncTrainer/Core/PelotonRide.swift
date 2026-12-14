import Foundation

// Same v1 workout, ride details and performance graph shapes as src/peloton.cpp.
struct WorkoutList: Decodable {
    let data: [Workout]

    struct Workout: Decodable, Equatable {
        let id: String
        let status: String
        let start_time: Double?
    }

    var current: Workout? {
        guard let first = data.first, first.status.uppercased() == "IN_PROGRESS",
              let start = first.start_time, start.isFinite, start > 0, start < 4_102_444_800 else { return nil }
        return first
    }
}

struct WorkoutDetails: Decodable {
    struct ClassInfo: Decodable {
        let id: String
        let title: String
        let fitness_discipline: String
        let duration: Int
    }

    let ride: ClassInfo?
}

struct PelotonTargets: Decodable {
    struct Range: Decodable {
        let lower: Int?
        let upper: Int?
        let name: String?

        func band(maximum: Int) -> Band? {
            guard let lower, let upper, 0 <= lower, lower <= upper, upper <= maximum, upper > 0 else { return nil }
            return Band(low: lower, high: upper)
        }
    }

    struct Segment: Decodable {
        struct Offsets: Decodable {
            let start: Int
            let end: Int
        }
        let offsets: Offsets
        let resistance_range: Range?
        let cadence_range: Range?
        let metrics: [Range]?
        let segment_type: String?

        var cue: Cue? {
            guard offsets.start >= 0, offsets.start <= offsets.end, offsets.end <= 86_400,
                  segment_type != "floor", segment_type != "free_mode" else { return nil }
            let cadence = (cadence_range ?? metrics?.first { $0.name == "cadence" })?.band(maximum: 250)
            let resistance = (resistance_range ?? metrics?.first { $0.name == "resistance" })?.band(maximum: 100)
            guard cadence != nil || resistance != nil else { return nil }
            return Cue(start: offsets.start, end: offsets.end, cadence: cadence, resistance: resistance)
        }
    }

    struct Metrics: Decodable {
        let target_metrics: [Segment]?
    }

    let instructor_cues: [Segment]?
    let target_metrics_data: Metrics?
    let target_metrics_performance_data: Metrics?

    var cues: [Cue] {
        for segments in [instructor_cues, target_metrics_data?.target_metrics, target_metrics_performance_data?.target_metrics] {
            let result = segments?.compactMap(\.cue).sorted { $0.start < $1.start } ?? []
            if !result.isEmpty { return result }
        }
        return []
    }
}
