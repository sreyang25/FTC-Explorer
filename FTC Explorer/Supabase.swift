import Foundation
import Supabase

let supabase = SupabaseClient(
    supabaseURL: ProjectEndpoint.url,
    supabaseKey: ProjectEndpoint.publishableKey
)

func testSupabaseConnection() async {
    do {
        let response = try await supabase
            .from("teams")
            .select("id, name, location")
            .execute()

        let result = String(
            data: response.data,
            encoding: .utf8
        ) ?? "No data"

        print("SUPABASE SUCCESS: \(result)")

    } catch {
        print("SUPABASE ERROR: \(error)")
    }
}
